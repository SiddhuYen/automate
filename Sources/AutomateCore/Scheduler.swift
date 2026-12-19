import Foundation

// Tracks schedule the calendar (BRAINSTORM-tracks-as-center.md §5). Google Calendar is only reachable through the
// claude.ai Calendar tools from a Claude run, so: one cheap read-only run fetches the next 14 days, Automate plans
// deterministically here, and approved blocks are written by one batched run. Events the scheduler didn't create are
// never changed.

/// The calendar block a task is planned in (`plannedEvent` on the node).
public struct PlannedEvent: Hashable, Sendable {
    public var id: String
    public var start: Date
    public var end: Date
    /// An existing block (e.g. #lifeplan) Automate linked, not one it created: never written to.
    public var linked: Bool

    public init(id: String, start: Date, end: Date, linked: Bool = false) {
        self.id = id; self.start = start; self.end = end; self.linked = linked
    }

    public init?(_ j: OrderedJSON) {
        guard let id = j["id"]?.string, let s = j["start"]?.string.flatMap(Scheduler.parseDate),
              let e = j["end"]?.string.flatMap(Scheduler.parseDate) else { return nil }
        self.init(id: id, start: s, end: e, linked: j["linked"]?.bool ?? false)
    }

    public var json: OrderedJSON {
        var pairs: [(String, OrderedJSON)] = [("id", .string(id)), ("start", .string(Scheduler.stamp(start))),
                                              ("end", .string(Scheduler.stamp(end)))]
        if linked { pairs.append(("linked", .bool(true))) }
        return .object(pairs)
    }
}

/// One event on his calendar (from Google's JSON).
public struct CalendarEvent: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var description: String
    public var declined: Bool

    public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, description: String = "",
                declined: Bool = false) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.allDay = allDay
        self.description = description; self.declined = declined
    }

    /// Written by Automate's scheduler (its description links back to a node).
    public var trackAddress: String? {
        guard let r = description.range(of: "automate://track/") else { return nil }
        let rest = description[r.upperBound...].prefix { !$0.isWhitespace && $0 != "<" && $0 != "\"" }
        return rest.isEmpty ? nil : String(rest)
    }
    public var isLifeplan: Bool { description.contains("#lifeplan") }

    /// An all-day event that means no work that day (holiday, family day, travel day).
    public var isDayOff: Bool {
        guard allDay else { return false }
        let t = title.lowercased()
        return ["no work", "day off", "holiday", "vacation", "family day", "travel day", "off day"].contains { t.contains($0) }
    }

    /// Takes time: timed and not declined, or an all-day day off.
    public var isBusy: Bool { !declined && (!allDay || isDayOff) }
}

/// What the read-only fetch run brought back.
public struct CalendarSnapshot: Codable, Equatable, Sendable {
    public var events: [CalendarEvent]
    public var fetchedAt: Date
    /// The range that was read: an event missing from it is gone.
    public var from: Date
    public var to: Date

    public init(events: [CalendarEvent], fetchedAt: Date, from: Date, to: Date) {
        self.events = events; self.fetchedAt = fetchedAt; self.from = from; self.to = to
    }
}

/// How long a task takes and what sort of work it is.
public struct Effort: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Proofs, psets, writing, demos: 60–180 min blocks, afternoon/evening.
        case deep
        /// Emails, forms, asks: 15–45 min slots, any time.
        case admin
        case errand
        case social
        /// Happens at a set time (in class, ask in person, a call, exam, meeting, presentation): never planned or
        /// rescheduled; once its time passes while open it asks "Did it happen?". ("event" in older files.)
        case moment

        /// From a file's `workType` ("event" is the old name for moment).
        public init?(workType: String) {
            if workType == "event" { self = .moment } else if let k = Kind(rawValue: workType) { self = k } else { return nil }
        }
    }
    public var minutes: Int
    public var kind: Kind
    /// Not stated in the file: guessed from the title.
    public var guessed: Bool
    public var kindGuessed: Bool
}

/// When to plan, and how.
public struct SchedulerRules: Equatable, Sendable {
    /// Earliest start, minutes after midnight (10:00).
    public var dayStart = 600
    /// Latest end (00:30, the next day when ≤ dayStart).
    public var dayEnd = 30
    /// Weekend nights (weekdays, 1 = Sunday … 7 = Saturday) use a later window: 11:00–01:30 Fri and Sat by default.
    public var weekendDays: Set<Int> = [6, 7]
    public var weekendStart = 11 * 60
    public var weekendEnd = 90
    public var buffer = 15
    /// Meals (minutes after midnight): nothing is planned over them.
    public var meals: [ClosedRange<Int>] = [(12 * 60)...(12 * 60 + 45), (18 * 60 + 30)...(19 * 60 + 15)]
    /// Deep work starts in the afternoon or evening.
    public var deepEarliest = 13 * 60
    public var deepMin = 60
    public var deepMax = 180
    public var adminMax = 45
    /// Only `me` tasks at least this long get a block.
    public var minMinutes = 30
    /// New blocks per day at most (minutes / count), so an evening isn't stacked.
    public var dailyCap = 300
    public var maxBlocksPerDay = 3
    /// Productive hours a day for capacity (free time beyond this doesn't count).
    public var productivePerDay = 360
    /// Suggestions cover this many days; tasks due within `lookahead` days are considered.
    public var horizonDays = 7
    public var lookaheadDays = 14

    public init() {}
}

public struct PlanSuggestion: Equatable, Identifiable, Sendable {
    public var address: String
    public var title: String
    public var trackId: String
    public var trackName: String
    public var start: Date
    public var end: Date
    public var effort: Effort
    /// "Track › goal › task".
    public var why: String
    /// Must end by (the due; for overdue tasks the goal above's due; nil = no limit).
    public var deadline: Date?
    /// No room a day early: it's on the due day.
    public var onDueDay = false
    /// A moment with a set time that isn't on the calendar yet: suggested as an event at that time.
    public var moment = false
    public var overdue = false
    /// From the bottom-up plan: why each level picked it (task's goal → … → track → calendar).
    public var chain: [BidReason]?
    /// Takes the place of this one event of his (deleted only when he approves this block, never automatically).
    public var replacesEvent: String?
    public var replacesTitle: String?
    /// Goes inside his slot of this name (the slot stays).
    public var inside: String?
    public var id: String { address + "@" + Scheduler.stamp(start) }
}

public struct Unplaced: Equatable, Sendable {
    public var address: String
    public var title: String
    public var reason: String
    public init(address: String, title: String, reason: String) { self.address = address; self.title = title; self.reason = reason }
}

public struct CapacityWarning: Equatable, Identifiable, Sendable {
    public var address: String
    public var title: String
    public var trackId: String
    public var trackName: String
    public var due: Date
    public var neededMinutes: Int
    public var freeMinutes: Int
    /// Other work (any track) due before then.
    public var otherMinutes: Int
    public var suggestion: String
    public var id: String { address }

    /// "Algorithms 'Final 90%+' needs ~14 h, 9 h free before Dec 9".
    public var isOverall: Bool { address.isEmpty }

    public var text: String {
        if isOverall {
            return "~\(Scheduler.hours(neededMinutes)) of work is due by " + due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                + ", ~\(Scheduler.hours(freeMinutes)) free"
        }
        if title == trackName { return "\(trackName) needs ~\(Scheduler.hours(neededMinutes)), \(Scheduler.hours(max(0, freeMinutes - otherMinutes))) free before " + due.formatted(.dateTime.month(.abbreviated).day()) }
        return "\(trackName) '\(title)' needs ~\(Scheduler.hours(neededMinutes)), \(Scheduler.hours(max(0, freeMinutes - otherMinutes))) free before "
            + due.formatted(.dateTime.month(.abbreviated).day())
    }
}

public enum SyncChange: Equatable, Sendable {
    case moved(address: String, start: Date, end: Date)
    case deleted(address: String)
    /// The block ended and the task is still open.
    case passed(address: String, title: String, end: Date)
}

public struct LifeplanLink: Equatable, Sendable {
    public var address: String
    public var taskTitle: String
    public var event: CalendarEvent
}

public enum Scheduler {
    // MARK: Dates

    static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    public static func parseDate(_ s: String) -> Date? {
        ISO8601DateFormatter().date(from: s) ?? isoFrac.date(from: s) ?? Tracks.dueDate(s)
    }

    /// ISO 8601 with the local offset ("2026-11-18T14:00:00-08:00").
    public static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: d)
    }

    /// Local wall time without an offset, as the Calendar tools want ("2026-11-18T14:00:00").
    public static func localTime(_ d: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: d)
    }

    public static func hours(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : (minutes % 60 == 0 || minutes >= 600 ? "\(Int((Double(minutes) / 60).rounded())) h"
                                           : String(format: "%.1f h", Double(minutes) / 60))
    }

    // MARK: Google's JSON

    /// Events from a `list_events` result ({"events": [...]}), or nil if it isn't one.
    public static func parseGoogleEvents(_ data: Data, calendar: Calendar = .current) -> [CalendarEvent]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["events"] as? [[String: Any]] else { return nil }
        return list.compactMap { parseGoogleEvent($0, calendar: calendar) }
    }

    /// One Google event object (as `create_event` / `update_event` return it), or nil if it's cancelled or has no
    /// id / times.
    public static func parseGoogleEvent(_ e: [String: Any], calendar: Calendar = .current) -> CalendarEvent? {
        let dayFormat = DateFormatter()
        dayFormat.locale = Locale(identifier: "en_US_POSIX")
        dayFormat.timeZone = calendar.timeZone
        dayFormat.dateFormat = "yyyy-MM-dd"
        func when(_ o: Any?) -> (Date, Bool)? {
            guard let o = o as? [String: Any] else { return nil }
            if let s = o["dateTime"] as? String, let d = parseDate(s) { return (d, false) }
            if let s = o["date"] as? String, let d = dayFormat.date(from: s) { return (d, true) }
            return nil
        }
        guard (e["status"] as? String) != "cancelled", let id = e["id"] as? String,
              let (start, allDay) = when(e["start"]), let (end, _) = when(e["end"]) else { return nil }
        let me = (e["attendees"] as? [[String: Any]])?.first { ($0["self"] as? Bool) == true }
        return CalendarEvent(id: id, title: e["summary"] as? String ?? "(no title)", start: start, end: end, allDay: allDay,
                             description: e["description"] as? String ?? "",
                             declined: (me?["responseStatus"] as? String) == "declined")
    }

    /// Events from one tool result's text: the JSON itself, or (when the CLI saved a big result to a file) that file.
    public static func eventsFromToolResult(_ text: String) -> [CalendarEvent]? {
        if let e = parseGoogleEvents(Data(text.utf8)) { return e }
        guard let r = text.range(of: #"saved to (/[^\s]+)"#, options: .regularExpression) else { return nil }
        let path = String(text[r].dropFirst("saved to ".count)).trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        return (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { parseGoogleEvents($0) }
    }

    // MARK: Effort

    static let eventWords = ["take the final", "take the exam", "exam", "interview", "present", "session", "meeting",
                             "attend", "class", "lecture", "recitation", "call ", "calls", "the final", "do the yc",
                             "quiz", "show-and-tell", "in person", "tutoring", "office hours"]
    /// First words that mean it happens at a set time (with someone, somewhere).
    static let momentVerbs: Set<String> = ["ask", "attend", "call", "meet", "present", "take", "interview", "hold", "go"]
    /// Quizzes done online aren't moments.
    static let onlineWords = ["lecture quiz", "online", "canvas", "autograded"]
    static let adminWords = ["email", "e-mail", "dm ", "message", "form", "ask ", "reply", "follow up", "follow-up", "book ",
                             "sign up", "register", "join ", "send", "submit ", "post ", "file the", "get the date",
                             "choose", "decide", "ok the", "mark ", "switch on", "pin ", "check ", "look up", "confirm"]
    static let deepWords = ["proof", "pset", "problem", "write", "draft", "essay", "composition", "review", "study", "practice",
                            "prep", "rehearse", "redo", "build", "implement", "code", "fix", "demo", "record", "read",
                            "mock", "slides", "entries", "research", "analy", "design", "test", "q1", "q2", "q3", "q4",
                            "q5", "q6", "q7", "q8", "vocab", "verbs", "grammar", "worksheet", "journal", "corrections"]
    static let errandWords = ["buy", "print", "pick up", "pack", "drop off", "return "]

    /// How long a task takes: its `estimate` / `workType`, else a guess from its title (deep 90, admin 30, errand 45,
    /// social 60, event 60; unknown words count as deep 60).
    /// The work type a title's words suggest (nil = no telling).
    static let adminVerbs: Set<String> = ["email", "e-mail", "dm", "message", "send", "ask", "reply", "follow", "book", "sign",
                                          "register", "join", "submit", "post", "file", "fill", "apply", "choose", "decide",
                                          "check", "confirm", "look", "mark", "switch", "pin", "ok", "text", "find", "get"]
    static let deepVerbs: Set<String> = ["write", "draft", "read", "redo", "review", "study", "practice", "prep", "prepare",
                                         "build", "fix", "implement", "record", "rehearse", "make", "design", "test", "solve",
                                         "finish", "proofread", "render", "port", "run", "collect", "film", "train", "analyze"]

    /// The work type a title's words suggest (nil = no telling). The leading verb decides first ("Email the TA
    /// about the review session" is an email, not a session).
    public static func guessKind(_ title: String) -> Effort.Kind? {
        let words = Evidence.normalized(title).split(separator: " ").map(String.init)
        let first = words.first ?? ""
        let t = " " + title.lowercased() + " "
        // "Ask Kim …", "Get the date from Kim": in person.
        if first == "ask" || (first == "get" && t.contains(" from ")) { return .moment }
        if adminVerbs.contains(first) { return .admin }
        if deepVerbs.contains(first) { return .deep }
        if momentVerbs.contains(first) { return .moment }
        if t.contains("quiz"), onlineWords.contains(where: t.contains) { return .deep }
        if eventWords.contains(where: t.contains) && !t.contains("prep") && !t.contains("rehearse") && !t.contains("review")
            && !t.contains("study") { return .moment }
        if deepWords.contains(where: t.contains) { return .deep }
        if errandWords.contains(where: t.contains) { return .errand }
        if adminWords.contains(where: t.contains) { return .admin }
        return nil
    }

    /// Effort, also counting a task as a moment when its due time is when a real calendar event happens (a class, a
    /// meeting: not his own #lifeplan / #school / #tracks work blocks).
    /// Within 5 minutes of the event's start, on the same day or the same weekday another week (weekly classes).
    static func sameSlot(_ due: Date, _ start: Date, calendar cal: Calendar = .current) -> Bool {
        if abs(due.timeIntervalSince(start)) <= 5 * 60 { return true }
        let a = cal.dateComponents([.weekday, .hour, .minute], from: due), b = cal.dateComponents([.weekday, .hour, .minute], from: start)
        guard a.weekday == b.weekday, let ah = a.hour, let am = a.minute, let bh = b.hour, let bm = b.minute else { return false }
        return abs((ah * 60 + am) - (bh * 60 + bm)) <= 5 && abs(due.timeIntervalSince(start)) < 28 * 86400
    }

    public static func effort(_ n: TrackNode, events: [CalendarEvent]) -> Effort {
        var e = effort(n)
        // A deadline that falls at class time ("Worksheet #3", handed in in class) is still work: only titles that
        // aren't clearly deep work or an errand count.
        guard n.workType == nil, e.kind != .moment, e.kind != .deep || guessKind(n.title) == nil, e.kind != .errand,
              Tracks.hasTime(n.due), let due = Tracks.dueDate(n.due) else { return e }
        if events.contains(where: { ev in
            !ev.allDay && !ev.declined && !isWorkBlock(ev) && !ev.isLifeplan
                && sameSlot(due, ev.start)
        }) {
            e.kind = .moment
            e.kindGuessed = true
        }
        return e
    }

    public static func effort(_ n: TrackNode) -> Effort {
        let guessedKind = guessKind(n.title)
        let kind = n.workType.flatMap { Effort.Kind(workType: $0) } ?? guessedKind ?? .deep
        let known = n.workType != nil || guessedKind != nil
        let guess: Int
        switch kind {
        case .deep: guess = known ? 90 : 60
        case .admin: guess = 30
        case .errand: guess = 45
        case .social, .moment: guess = 60
        }
        return Effort(minutes: n.estimate ?? guess, kind: kind, guessed: n.estimate == nil, kindGuessed: n.workType == nil)
    }

    // MARK: Free time

    /// The planning window of a day ([start, end), end may be after midnight).
    static func window(_ day: Date, _ r: SchedulerRules, _ cal: Calendar) -> (Date, Date) {
        let d = cal.startOfDay(for: day)
        let weekend = r.weekendDays.contains(cal.component(.weekday, from: d))
        let (from, to) = weekend ? (r.weekendStart, r.weekendEnd) : (r.dayStart, r.dayEnd)
        let start = d.addingTimeInterval(TimeInterval(from * 60))
        let endDay = to <= from ? cal.date(byAdding: .day, value: 1, to: d)! : d
        return (start, endDay.addingTimeInterval(TimeInterval(to * 60)))
    }

    /// Free intervals of a day: its window minus busy events (± buffer), meals and the past.
    public static func freeIntervals(day: Date, events: [CalendarEvent], rules r: SchedulerRules, now: Date,
                                     calendar cal: Calendar = .current, extraBusy: [(Date, Date)] = []) -> [(Date, Date)] {
        var (ws, we) = window(day, r, cal)
        if events.contains(where: { $0.isDayOff && $0.start <= ws && $0.end > ws }) { return [] }
        ws = max(ws, roundUp(now))
        guard ws < we else { return [] }
        let d = cal.startOfDay(for: day)
        var busy: [(Date, Date)] = events.filter { $0.isBusy && !$0.allDay }.map {
            ($0.start.addingTimeInterval(TimeInterval(-r.buffer * 60)), $0.end.addingTimeInterval(TimeInterval(r.buffer * 60)))
        }
        busy += r.meals.map { (d.addingTimeInterval(TimeInterval($0.lowerBound * 60)), d.addingTimeInterval(TimeInterval($0.upperBound * 60))) }
        busy += extraBusy.map { ($0.0.addingTimeInterval(TimeInterval(-r.buffer * 60)), $0.1.addingTimeInterval(TimeInterval(r.buffer * 60))) }
        var free = [(ws, we)]
        for (bs, be) in busy where be > ws && bs < we {
            free = free.flatMap { (fs, fe) -> [(Date, Date)] in
                guard be > fs && bs < fe else { return [(fs, fe)] }
                var out: [(Date, Date)] = []
                if bs > fs { out.append((fs, bs)) }
                if be < fe { out.append((be, fe)) }
                return out
            }
        }
        return free.map { (roundUp($0.0), $0.1) }.filter { $0.1.timeIntervalSince($0.0) >= 15 * 60 }
    }

    public static func roundUp(_ d: Date) -> Date {
        let q: TimeInterval = 15 * 60
        return Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / q).rounded(.up) * q)
    }

    /// Productive free minutes from now until `until` (each day capped at `productivePerDay`). Days past the read
    /// range are counted as if empty.
    public static func freeMinutes(until: Date, events: [CalendarEvent], rules r: SchedulerRules, now: Date,
                                   calendar cal: Calendar = .current) -> Int {
        var total = 0
        var day = cal.startOfDay(for: now)
        while day < until {
            var mins = 0
            for (s, e) in freeIntervals(day: day, events: events, rules: r, now: now, calendar: cal) where s < until {
                mins += Int(min(e, until).timeIntervalSince(s) / 60)
            }
            total += min(mins, r.productivePerDay)
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        return total
    }

    // MARK: Planning

    /// A task's finish-by: its due (or the nearest due above it). Returns (due, overdue).
    static func effectiveDue(_ track: Track, path: [String], cal: Calendar) -> Date? {
        for n in stride(from: path.count, through: 1, by: -1) {
            if let d = track.node(at: Array(path.prefix(n)))?.due.flatMap({ Tracks.dueDate($0, calendar: cal) }) { return d }
        }
        return Tracks.dueDate(track.goalDate, calendar: cal)
    }

    /// The nearest due date above a task (or the track's goal date) that's still ahead.
    static func futureDue(_ track: Track, path: [String], now: Date, cal: Calendar) -> Date? {
        for n in stride(from: path.count - 1, through: 1, by: -1) {
            if let d = track.node(at: Array(path.prefix(n)))?.due.flatMap({ Tracks.dueDate($0, calendar: cal) }), d > now { return d }
        }
        return Tracks.dueDate(track.goalDate, calendar: cal).flatMap { $0 > now ? $0 : nil }
    }

    public static func why(_ track: Track, path: [String]) -> String {
        ([track.name] + (1...max(path.count, 1)).compactMap { $0 <= path.count ? track.node(at: Array(path.prefix($0)))?.title : nil })
            .joined(separator: " › ")
    }

    /// Plan open, unblocked `me` tasks (≥ minMinutes, not events, not planned yet, not skipped) into free slots over
    /// the next `horizonDays`: overdue ones first in the earliest slot, the rest by finish-by date (due − 1 day),
    /// deep work from the afternoon in 60–180 min blocks, admin in 15–45 min slots, a few blocks a day at most.
    public static func plan(tracks: [Track], events: [CalendarEvent], rules r: SchedulerRules, now: Date,
                            skip: Set<String> = [], calendar cal: Calendar = .current) -> (suggestions: [PlanSuggestion], unplaced: [Unplaced]) {
        struct Job { var item: TrackItem; var track: Track; var effort: Effort; var due: Date?; var deadline: Date?; var overdue: Bool }
        let lookahead = cal.date(byAdding: .day, value: r.lookaheadDays, to: now)!
        var jobs: [Job] = []
        for t in tracks where t.group != "parked" {
            for item in Tracks.openItems(t, in: tracks, includeHeld: false, now: now, calendar: cal) {
                let n = item.node
                guard n.isTask, n.owner == "me", n.plannedEvent == nil, !skip.contains(item.id) else { continue }
                let e = effort(n, events: events)
                guard e.kind != .moment, e.minutes >= r.minMinutes else { continue }
                let due = effectiveDue(t, path: item.path, cal: cal)
                let overdue = due.map { $0 < now } ?? false
                guard overdue || n.status == .inProgress || (due.map { $0 <= lookahead } ?? false) else { continue }
                // Overdue: as soon as possible, but still before the goal it's part of is due.
                let deadline = overdue ? futureDue(t, path: item.path, now: now, cal: cal) : due
                jobs.append(Job(item: item, track: t, effort: e, due: due, deadline: deadline, overdue: overdue))
            }
        }
        jobs.sort { a, b in
            if a.overdue != b.overdue { return a.overdue }
            if a.overdue { return (a.due ?? .distantPast) < (b.due ?? .distantPast) }
            let ip = (a.item.node.status == .inProgress, b.item.node.status == .inProgress)
            if ip.0 != ip.1 { return ip.0 }
            return (a.deadline ?? .distantFuture, a.item.id) < (b.deadline ?? .distantFuture, b.item.id)
        }

        var placed: [(Date, Date)] = []
        var perDay: [Date: (Int, Int)] = [:]
        var out: [PlanSuggestion] = []
        var unplaced: [Unplaced] = []
        let days = (0..<r.horizonDays).map { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now))! }
        for job in jobs {
            let length: Int
            switch job.effort.kind {
            case .deep: length = min(max(job.effort.minutes, r.deepMin), r.deepMax)
            case .admin: length = min(max(job.effort.minutes, 15), r.adminMax)
            default: length = min(job.effort.minutes, r.deepMax)
            }
            // Finish a day early when there's room; else on the due day itself (marked).
            let early = job.overdue ? nil : job.deadline.flatMap { cal.date(byAdding: .day, value: -1, to: $0) }
            let tries: [(Date?, Bool)] = early.map { $0 > now ? [($0, false), (job.deadline, true)] : [(job.deadline, true)] } ?? [(job.deadline, false)]
            var done = false
            for (limit, late) in tries where !done {
                for day in days where !done {
                    let used = perDay[day] ?? (0, 0)
                    guard used.0 + length <= r.dailyCap || used.1 == 0, used.1 < r.maxBlocksPerDay else { continue }
                    for (fs, fe) in freeIntervals(day: day, events: events, rules: r, now: now, calendar: cal, extraBusy: placed) {
                        var s = fs
                        if job.effort.kind == .deep, !job.overdue {
                            s = max(s, day.addingTimeInterval(TimeInterval(r.deepEarliest * 60)))
                        }
                        let end = s.addingTimeInterval(TimeInterval(length * 60))
                        guard end <= fe else { continue }
                        if let limit, end > limit { continue }
                        // Admin and errands don't go past midnight.
                        if job.effort.kind != .deep, end > cal.date(byAdding: .day, value: 1, to: day)! { continue }
                        var sug = PlanSuggestion(address: job.item.id, title: job.item.title, trackId: job.track.id,
                                                 trackName: job.track.name, start: s, end: end, effort: job.effort,
                                                 why: why(job.track, path: job.item.path), deadline: job.deadline)
                        sug.onDueDay = late && !job.overdue
                        sug.overdue = job.overdue
                        out.append(sug)
                        placed.append((s, end))
                        perDay[day] = (used.0 + length, used.1 + 1)
                        done = true
                        break
                    }
                }
            }
            if !done {
                let reason = job.deadline.map { "no free \(hours(length)) slot before " + $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
                    ?? "no free \(hours(length)) slot in the next \(r.horizonDays) days"
                if job.deadline.map({ $0 <= days.last!.addingTimeInterval(86400) }) ?? true {
                    unplaced.append(Unplaced(address: job.item.id, title: job.item.title, reason: reason))
                }
            }
        }
        // Moments (a set time) in the next days that aren't on the calendar: suggest the event itself.
        let horizonEnd = days.last!.addingTimeInterval(86400)
        for t in tracks where t.group != "parked" {
            for item in Tracks.openItems(t, in: tracks, includeHeld: false, now: now, calendar: cal) {
                let n = item.node
                guard n.isTask, n.owner == "me", n.plannedEvent == nil, !skip.contains(item.id), Tracks.hasTime(n.due),
                      let at = Tracks.dueDate(n.due, calendar: cal), at > now, at < horizonEnd else { continue }
                let e = effort(n, events: events)
                guard e.kind == .moment else { continue }
                let end = at.addingTimeInterval(TimeInterval(min(e.minutes, r.deepMax) * 60))
                if events.contains(where: { !$0.allDay && !$0.declined && $0.start < end && $0.end > at }) { continue }
                var sug = PlanSuggestion(address: item.id, title: n.title, trackId: t.id, trackName: t.name, start: at, end: end,
                                         effort: e, why: why(t, path: item.path), deadline: at)
                sug.moment = true
                out.append(sug)
            }
        }
        return (out.sorted { $0.start < $1.start }, unplaced)
    }

    /// Open `me` moments whose time has passed (in the last 2 weeks): "Did it happen?".
    public static func passedMoments(tracks: [Track], events: [CalendarEvent], now: Date,
                                     calendar cal: Calendar = .current) -> [(address: String, title: String, at: Date)] {
        var out: [(String, String, Date)] = []
        for t in tracks where t.group != "parked" {
            for item in Tracks.openItems(t, in: tracks, includeHeld: false, now: now, calendar: cal) {
                let n = item.node
                guard n.isTask, n.owner == "me", let at = Tracks.dueDate(n.due, calendar: cal), at < now,
                      at > now.addingTimeInterval(-14 * 86400), effort(n, events: events).kind == .moment else { continue }
                out.append((item.id, n.title, at))
            }
        }
        return out
    }

    // MARK: Capacity

    /// Blocks set aside for tracked work (#school / #tracks / planned by Automate): time for the work, not against it.
    public static func isWorkBlock(_ e: CalendarEvent) -> Bool {
        e.trackAddress != nil || e.description.contains("#school") || e.description.contains("#tracks")
    }

    /// Capacity per goal with a due date (a track's own goal: its goalDate, within `capacityDays`): its open `me`
    /// work vs productive free time before the due (work blocks count as free), after other work due first. A goal
    /// warns when it's what tips the balance; one "overall" warning marks the earliest date the total doesn't fit
    /// (overdue work counts as due now). Planned and linked blocks count as done for their task.
    public static func capacity(tracks: [Track], events: [CalendarEvent], rules r: SchedulerRules, now: Date,
                                capacityDays: Int = 28, calendar cal: Calendar = .current) -> [CapacityWarning] {
        struct Need { var address: String; var due: Date; var minutes: Int; var overdue: Bool }
        var tasks: [Need] = []
        for t in tracks where t.group != "parked" {
            for item in Tracks.openItems(t, in: tracks, includeHeld: true, now: now, calendar: cal) {
                let n = item.node
                guard n.isTask, n.owner == "me" else { continue }
                let e = effort(n, events: events)
                guard e.kind != .moment else { continue }
                var mins = e.minutes
                if let p = n.plannedEvent, p.end > now { mins -= Int(p.end.timeIntervalSince(max(p.start, now)) / 60) }
                guard mins > 0, let due = effectiveDue(t, path: item.path, cal: cal) else { continue }
                tasks.append(Need(address: item.id, due: max(due, now), minutes: mins, overdue: due < now))
            }
        }
        let busy = events.filter { !isWorkBlock($0) }
        var freeCache: [Date: Int] = [:]
        func free(_ d: Date) -> Int {
            if let f = freeCache[d] { return f }
            let f = freeMinutes(until: d, events: busy, rules: r, now: now, calendar: cal)
            freeCache[d] = f
            return f
        }
        let limit = cal.date(byAdding: .day, value: capacityDays, to: now)!
        var out: [CapacityWarning] = []

        // The earliest date where everything due by then doesn't fit.
        for due in Set(tasks.map(\.due)).filter({ $0 <= limit && $0 > now.addingTimeInterval(3600) }).sorted() {
            let total = tasks.filter { $0.due <= due }
            let need = total.reduce(0) { $0 + $1.minutes }
            let f = free(due)
            if need > f + 60 {
                let overdue = total.filter(\.overdue)
                let od = overdue.reduce(0) { $0 + $1.minutes }
                out.append(CapacityWarning(address: "", title: "Everything due by then", trackId: "", trackName: "All tracks",
                                           due: due, neededMinutes: need, freeMinutes: f, otherMinutes: 0,
                                           suggestion: (od > 0 ? "\(overdue.count) overdue tasks (~\(hours(od))) count as due now. " : "")
                                            + "Drop or park what matters least, ask for extensions, or check off what's already done."))
                break
            }
        }

        for t in tracks where t.group != "parked" {
            func walk(_ n: TrackNode, _ path: [String]) {
                guard !Tracks.isComplete(n), !n.isDropped, !n.isTask else { return }
                let dueText = path.isEmpty ? t.goalDate : n.due
                if let due = Tracks.dueDate(dueText, calendar: cal), due > now, due <= limit {
                    let prefix = ([t.id] + path).joined(separator: "/")
                    func under(_ a: String) -> Bool { a == prefix || a.hasPrefix(prefix + "/") }
                    let needed = tasks.filter { under($0.address) }.reduce(0) { $0 + $1.minutes }
                    let other = tasks.filter { !under($0.address) && $0.due <= due }.reduce(0) { $0 + $1.minutes }
                    let f = free(due)
                    // It tips the balance: there was room before it, and it doesn't fit in what's left.
                    if needed >= 60, other < f, needed > f - other {
                        out.append(CapacityWarning(address: prefix, title: path.isEmpty ? t.name : n.title, trackId: t.id,
                                                   trackName: t.name, due: due, neededMinutes: needed, freeMinutes: f,
                                                   otherMinutes: other, suggestion: suggestion(n, track: t, path: path)))
                    }
                }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
        }
        // A goal and the goal above it warning about the same squeeze: keep the more specific one.
        let goals = out.filter { !$0.address.isEmpty }
        return out.filter { w in w.address.isEmpty || !goals.contains { $0.address != w.address && $0.address.hasPrefix(w.address + "/") && $0.due <= w.due } }
            .sorted { ($0.address.isEmpty ? 0 : 1, $0.due) < ($1.address.isEmpty ? 0 : 1, $1.due) }
    }

    static func suggestion(_ n: TrackNode, track: Track, path: [String]) -> String {
        let parts = n.children.filter { !Tracks.isComplete($0) && !$0.isDropped }
            .map { c -> (String, Int) in
                var mins = 0
                func sum(_ x: TrackNode) { if x.isTask, x.owner == "me", !x.done { mins += effort(x).minutes }; x.children.forEach(sum) }
                sum(c)
                return (c.title, mins)
            }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
        let biggest = parts.prefix(2).map { "\"\($0.0)\" (~\(hours($0.1)))" }.joined(separator: " or ")
        return biggest.isEmpty ? "Move the due date, or park something else this week."
            : "Trim, drop or park \(biggest), shift the due date, or park another track this week."
    }

    // MARK: Sync

    /// Compare planned blocks with what's on the calendar: moved, deleted (missing from the range that was read),
    /// or ended while the task is still open.
    public static func sync(tracks: [Track], snapshot: CalendarSnapshot, now: Date) -> [SyncChange] {
        var out: [SyncChange] = []
        let byId = Dictionary(snapshot.events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in tracks {
            func walk(_ n: TrackNode, _ path: [String]) {
                let address = ([t.id] + path).joined(separator: "/")
                if let p = n.plannedEvent, !Tracks.isComplete(n) {
                    if let e = byId[p.id] {
                        if abs(e.start.timeIntervalSince(p.start)) > 59 || abs(e.end.timeIntervalSince(p.end)) > 59 {
                            out.append(.moved(address: address, start: e.start, end: e.end))
                            if e.end < now { out.append(.passed(address: address, title: n.title, end: e.end)) }
                        } else if p.end < now {
                            out.append(.passed(address: address, title: n.title, end: p.end))
                        }
                    } else if p.start >= snapshot.from && p.start < snapshot.to {
                        out.append(.deleted(address: address))
                    } else if p.end < now {
                        out.append(.passed(address: address, title: n.title, end: p.end))
                    }
                }
                for c in n.children { walk(c, path + [c.id]) }
            }
            walk(t.root, [])
        }
        return out
    }

    // MARK: Linking existing blocks

    static let stopwords: Set<String> = ["a", "an", "the", "and", "or", "to", "of", "for", "in", "on", "at", "with", "your",
                                         "my", "then", "it", "is", "be", "by", "from", "if", "do", "de", "des", "la", "le",
                                         "les", "du", "et", "cs", "college", "spanish", "todo", "to-do", "s", "+"]

    static func tokens(_ s: String) -> Set<String> {
        Set(Evidence.normalized(s).split(separator: " ").map(String.init)
            .filter { !stopwords.contains($0) && ($0.count > 1 || $0.allSatisfy(\.isNumber)) })
    }

    /// Existing #lifeplan / #tracks / #school blocks whose title clearly names an open task without a planned block:
    /// at least 2 of the task's meaningful words, and 2/3 of them, appear in the event's title. Pairs are assigned
    /// best first (word overlap), so a block goes to the task it names most closely; a task whose best blocks tie
    /// (several "Spanish final prep: …") isn't linked. Blocks that ended, come after the task's due, or that Automate
    /// made aren't linked; each block and each task links once.
    public static func lifeplanLinks(tracks: [Track], events: [CalendarEvent], now: Date) -> [LifeplanLink] {
        let candidates = events.filter { !$0.allDay && $0.end > now && $0.trackAddress == nil
            && ($0.isLifeplan || $0.description.contains("#tracks") || $0.description.contains("#school")) }
        struct Pair { var item: TrackItem; var event: CalendarEvent; var score: Double }
        var pairs: [Pair] = []
        var ambiguous = Set<String>()
        for t in tracks where t.group != "parked" {
            for item in Tracks.openItems(t, in: tracks, includeHeld: true, now: now) where item.node.isTask && item.node.plannedEvent == nil {
                let want = tokens(item.title)
                guard want.count >= 2 else { continue }
                let due = Tracks.dueDate(item.node.due)
                var mine: [Pair] = []
                for e in candidates {
                    if let due, e.start > due { continue }
                    let have = tokens(e.title)
                    let shared = want.intersection(have).count
                    guard shared >= 2, Double(shared) >= Double(want.count) * 2.0 / 3.0 else { continue }
                    // How much of the task the block names; overlap breaks ties.
                    let coverage = Double(shared) / Double(want.count)
                    mine.append(Pair(item: item, event: e, score: coverage + 0.01 * Double(shared) / Double(want.union(have).count)))
                }
                mine.sort { $0.score > $1.score }
                if mine.count > 1, abs(mine[0].score - mine[1].score) < 1e-9,
                   tokens(mine[0].event.title) != tokens(mine[1].event.title) { ambiguous.insert(item.id) }
                pairs += mine
            }
        }
        pairs.sort { ($0.score, -$0.event.start.timeIntervalSince1970) > ($1.score, -$1.event.start.timeIntervalSince1970) }
        var usedEvents = Set<String>(), usedTasks = Set<String>()
        var out: [LifeplanLink] = []
        for p in pairs where !ambiguous.contains(p.item.id) && !usedEvents.contains(p.event.id) && !usedTasks.contains(p.item.id) {
            usedEvents.insert(p.event.id)
            usedTasks.insert(p.item.id)
            out.append(LifeplanLink(address: p.item.id, taskTitle: p.item.title, event: p.event))
        }
        return out.sorted { $0.event.start < $1.event.start }
    }

    /// The tracks with these blocks set as planned (in memory; the app also writes them to the file).
    public static func applying(_ planned: [String: PlannedEvent], to tracks: [Track]) -> [Track] {
        tracks.map { t in
            var t = t
            let id = t.id
            func walk(_ n: inout TrackNode, _ path: [String]) {
                if let p = planned[([id] + path).joined(separator: "/")] { n.plannedEvent = p }
                for i in n.children.indices { walk(&n.children[i], path + [n.children[i].id]) }
            }
            walk(&t.root, [])
            return t
        }
    }

    // MARK: Runs

    /// The fetch run: read the next 14 days with list_events, one call per day (so no result is too big).
    public static func fetchPrompt(from: Date, days: Int, calendar cal: Calendar = .current) -> String {
        let calls = (0..<days).map { n -> String in
            let s = cal.date(byAdding: .day, value: n, to: from)!, e = cal.date(byAdding: .day, value: n + 1, to: from)!
            return "- startTime \(localTime(s, calendar: cal)), endTime \(localTime(e, calendar: cal))"
        }
        return """
        Read-only calendar read for Automate. Call mcp__claude_ai_Google_Calendar__list_events on the primary calendar \
        once for each of these days, with orderBy "startTime" and pageSize 250 (nothing else; never create, change or \
        delete anything):
        \(calls.joined(separator: "\n"))
        Automate reads the tool results itself. When all calls are done, reply with only: DONE <number of calls>
        """
    }

    public struct WriteItem: Equatable, Sendable {
        public var key: String
        public var title: String
        public var start: Date
        public var end: Date
        public var description: String
        public var colorId: String?
        public init(key: String, title: String, start: Date, end: Date, description: String, colorId: String?) {
            self.key = key; self.title = title; self.start = start; self.end = end; self.description = description
            self.colorId = colorId
        }
    }

    /// The event description: the why-chain, the link back to the node, and #tracks.
    public static func eventDescription(why: String, address: String) -> String {
        "\(why)\nautomate://track/\(address)\n#tracks (planned by Automate)"
    }

    public static func writePrompt(_ items: [WriteItem], calendar cal: Calendar = .current) -> String {
        let lines = items.map { i -> String in
            var o: [String: String] = ["key": i.key, "summary": i.title, "startTime": localTime(i.start, calendar: cal),
                                       "endTime": localTime(i.end, calendar: cal), "description": i.description]
            if let c = i.colorId { o["colorId"] = c }
            let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        return """
        Calendar write for Automate (approved by the user). For EACH item below, call \
        mcp__claude_ai_Google_Calendar__create_event on the primary calendar with exactly its summary, startTime, \
        endTime, description and colorId, plus notificationLevel "NONE", and no attendees, no Meet link, no \
        recurrence. Don't create anything else, and never change or delete other events.
        \(lines.joined(separator: "\n"))
        Reply with ONLY a JSON array of what was created: [{"key": "...", "id": "<the created event's id>"}]
        """
    }

    /// One approved replacement: delete exactly one event, then create the new block.
    public static func replacePrompt(deleteId: String, deleteTitle: String, item: WriteItem, calendar cal: Calendar = .current) -> String {
        var o: [String: String] = ["key": item.key, "summary": item.title, "startTime": localTime(item.start, calendar: cal),
                                   "endTime": localTime(item.end, calendar: cal), "description": item.description]
        if let c = item.colorId { o["colorId"] = c }
        let line = String(decoding: (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
        return """
        Calendar replacement for Automate (approved by the user, for this one event only). On the primary calendar:
        1. Call mcp__claude_ai_Google_Calendar__delete_event with eventId "\(deleteId)" ("\(deleteTitle)") and \
        notificationLevel "NONE". Delete only this event id: if it is an instance of a recurring event, only this instance, \
        never the series. \(Bids.deleteRule)
        2. Then call mcp__claude_ai_Google_Calendar__create_event with exactly this summary, startTime, endTime, \
        description and colorId, plus notificationLevel "NONE", no attendees, no Meet link, no recurrence:
        \(line)
        Never change or delete anything else. Reply with ONLY: {"deleted": true|false, "created": [{"key": "...", "id": "<new event id>"}]}
        """
    }

    /// Whether the replacement run deleted the event (its reply says so, or a delete result names it as cancelled).
    public static func replacementDeleted(reply: String, toolResults: [String], eventId: String) -> Bool {
        if let s = reply.firstIndex(of: "{"), let e = reply.lastIndex(of: "}"), s < e,
           let o = try? JSONSerialization.jsonObject(with: Data(reply[s...e].utf8)) as? [String: Any], let d = o["deleted"] as? Bool {
            return d
        }
        return toolResults.contains { $0.contains(eventId) && $0.contains("cancelled") }
    }

    /// The created events' ids by key: from the reply's JSON, else matched from create_event results by title + start.
    public static func parseWritten(reply: String, toolResults: [String], items: [WriteItem]) -> [String: String] {
        var out: [String: String] = [:]
        if let s = reply.firstIndex(of: "["), let e = reply.lastIndex(of: "]"), s < e,
           let arr = try? JSONSerialization.jsonObject(with: Data(reply[s...e].utf8)) as? [[String: Any]] {
            for o in arr { if let k = o["key"] as? String, let id = o["id"] as? String, !id.isEmpty { out[k] = id } }
        }
        for text in toolResults {
            guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let id = o["id"] as? String else { continue }
            let title = o["summary"] as? String
            let start = ((o["start"] as? [String: Any])?["dateTime"] as? String).flatMap(parseDate)
            if let item = items.first(where: { i in
                out[i.key] == nil && i.title == title && (start.map { abs($0.timeIntervalSince(i.start)) < 60 } ?? false)
            }) {
                out[item.key] = id
            }
        }
        return out
    }

    /// Google Calendar color ids "1"…"11", one per track by its place in the file.
    public static func colorId(trackIndex: Int) -> String { String(trackIndex % 11 + 1) }
}

/// Scheduler state kept between launches (<data>/schedule.json).
public struct ScheduleState: Codable, Equatable, Sendable {
    /// Suggestions you skipped: address → not suggested again until.
    public var skipped: [String: Date] = [:]
    public var lastFetchError: String?
    public var lastWriteError: String?
    public var lastWriteAt: Date?
    /// Router events already applied ("type|node|title|email"), the last 300.
    public var routerSeen: [String]?
    /// The numbered tracks texts sent lately (morning, evening), so replies match the numbers he saw.
    public var sentTexts: [SentTracksText]?
    /// `remind: true` nudges sent: address → the due they were for.
    public var nudged: [String: String]?
    public var lastEvening: Date?
    /// The evening check-in's reply was taken (so only the first free-text reply counts as the check-in).
    public var eveningAnswered: Bool?
    /// The tree a week ago (the weekly review compares with it), and the latest review.
    public var treeSnapshot: TreeSnapshot?
    public var lastReview: WeeklyReview?
    public var reviewDismissed: Bool?
    public init() {}
}
