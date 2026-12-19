import CryptoKit
import Foundation

// Bottom-up day planning ("bids"). Every goal says what it would do today if the whole day were its own: a lowest-level
// goal from its open tasks, a parent goal from its parts' lists, up to each track. Then a planner fits the tracks'
// lists into the real calendar. Each list is cached on a hash of its subtree (tasks, statuses, dues, notes), so only
// goals that changed are asked again. Runs: one haiku run per track for everything below the track (bottom-up in one
// reply), sonnet for the tracks themselves (a few per run) and for the planner. Everything a model says is checked
// here: a goal can only pick from its own tasks and its parts' lists, and blocks only go into real free time.

/// Why something is on a list, at one level ("Algorithms › PS9": "due Mon, biggest gap").
public struct BidReason: Codable, Hashable, Sendable {
    /// The node that gave the reason ("calendar" for the planner).
    public var address: String
    public var title: String
    public var reason: String
    public init(address: String, title: String, reason: String) {
        self.address = address; self.title = title; self.reason = reason
    }
}

/// One entry on a goal's "whole day for me" list.
public struct BidItem: Codable, Hashable, Sendable {
    /// The task's address.
    public var task: String
    public var title: String
    /// How much of it to do today.
    public var minutes: Int
    /// This level's one-line reason.
    public var reason: String
    /// The reasons from the levels below that put it on the list (its own goal first).
    public var chain: [BidReason]
    public init(task: String, title: String, minutes: Int, reason: String, chain: [BidReason] = []) {
        self.task = task; self.title = title; self.minutes = minutes; self.reason = reason; self.chain = chain
    }
}

/// A goal's (or a track's) list.
public struct NodeBid: Codable, Equatable, Sendable {
    public var address: String
    public var title: String
    /// The hash it was made for (the cache key).
    public var key: String
    public var items: [BidItem]
    /// 0 = the track itself.
    public var depth: Int
    /// "haiku", "sonnet", "rule" (no run needed: nothing open, or nothing to choose) or "fallback" (the run failed).
    public var source: String
    public var madeAt: Date
    public init(address: String, title: String, key: String, items: [BidItem], depth: Int, source: String, madeAt: Date) {
        self.address = address; self.title = title; self.key = key; self.items = items; self.depth = depth
        self.source = source; self.madeAt = madeAt
    }
    public var minutes: Int { items.reduce(0) { $0 + $1.minutes } }
}

/// One block the planner put on the day.
public struct PlanBlock: Codable, Hashable, Sendable, Identifiable {
    public var task: String
    public var title: String
    public var trackId: String
    public var start: Date
    public var end: Date
    /// Effort.Kind raw value.
    public var kind: String
    /// task's goal → … → track → calendar.
    public var chain: [BidReason]
    /// The one replaceable event it takes the place of (deleted only when he approves this block).
    public var replaces: String?
    public var replacesTitle: String?
    /// His slot it goes inside (e.g. "garden"): the slot stays on the calendar.
    public var insideId: String?
    public var inside: String?
    public init(task: String, title: String, trackId: String, start: Date, end: Date, kind: String, chain: [BidReason],
                replaces: String? = nil, replacesTitle: String? = nil, insideId: String? = nil, inside: String? = nil) {
        self.task = task; self.title = title; self.trackId = trackId; self.start = start; self.end = end; self.kind = kind
        self.chain = chain; self.replaces = replaces; self.replacesTitle = replacesTitle; self.insideId = insideId; self.inside = inside
    }
    public var id: String { task + "@" + Scheduler.stamp(start) }
    public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
    /// The calendar's reason (the last link).
    public var calendarReason: String? { chain.last { $0.address == "calendar" }?.reason }
}

public struct LeftOut: Codable, Hashable, Sendable {
    public var task: String
    public var title: String
    public var reason: String
    public init(task: String, title: String, reason: String) { self.task = task; self.title = title; self.reason = reason }
}

public struct RunStat: Codable, Equatable, Sendable {
    public var label: String
    public var model: String
    public var seconds: Double
    public var costUSD: Double?
    public var ok: Bool
    public var error: String?
    public init(label: String, model: String, seconds: Double, costUSD: Double?, ok: Bool, error: String? = nil) {
        self.label = label; self.model = model; self.seconds = seconds; self.costUSD = costUSD; self.ok = ok; self.error = error
    }
}

public struct ReplanStats: Codable, Equatable, Sendable {
    public var runs: [RunStat] = []
    /// Goals and tracks with open work this time.
    public var nodes = 0
    /// Asked again (their subtree changed), taken from the cache, or decided without a run.
    public var rebid = 0
    public var cached = 0
    public var ruled = 0
    public var seconds: Double = 0
    public var plannerReused = false
    public init() {}
    /// What the runs would have cost on the API (a Max plan pays nothing per run).
    public var costUSD: Double { runs.compactMap(\.costUSD).reduce(0, +) }
    public var summary: String {
        var s = "\(runs.count) run\(runs.count == 1 ? "" : "s"), \(Int(seconds.rounded())) s"
        s += " · \(rebid) asked, \(cached) cached, \(ruled) without a run"
        if plannerReused { s += " · planner unchanged" }
        let failed = runs.filter { !$0.ok }.count
        if failed > 0 { s += " · \(failed) failed (rule-based lists used)" }
        return s
    }
}

/// The day's plan.
public struct BidPlan: Codable, Equatable, Sendable {
    /// "yyyy-MM-dd".
    public var day: String
    public var madeAt: Date
    public var blocks: [PlanBlock]
    public var leftOut: [LeftOut]
    public var note: String?
    public var stats: ReplanStats
    /// The planner's own cache key.
    public var key: String
    /// "sonnet" or "rule" (the planner run failed or wasn't possible).
    public var source: String
    public init(day: String, madeAt: Date, blocks: [PlanBlock], leftOut: [LeftOut], note: String?, stats: ReplanStats,
                key: String, source: String) {
        self.day = day; self.madeAt = madeAt; self.blocks = blocks; self.leftOut = leftOut; self.note = note
        self.stats = stats; self.key = key; self.source = source
    }
}

/// <data>/bids.json.
public struct BidCache: Codable, Equatable, Sendable {
    public var bids: [String: NodeBid] = [:]
    public var plan: BidPlan?
    /// The day the once-a-day re-plan last ran ("yyyy-MM-dd").
    public var lastDaily: String?
    public init() {}
}

/// One model run the pipeline asks for.
public struct BidRun: Sendable {
    public enum Kind: String, Sendable { case low, top, planner }
    public var kind: Kind
    public var model: String
    public var label: String
    public var prompt: String
    public var system: String
}

public struct BidRunResult: Sendable {
    public var text: String?
    public var costUSD: Double?
    public var error: String?
    public init(text: String?, costUSD: Double? = nil, error: String? = nil) {
        self.text = text; self.costUSD = costUSD; self.error = error
    }
}

public typealias BidRunner = @Sendable (BidRun) async -> BidRunResult

public enum Bids {
    /// A whole day given to one goal: what its list may add up to.
    public static let dayMinutes = 480
    /// Nothing planned in the last half hour before sleep.
    public static let windDown = 30
    /// New blocks the planner may add to a day (minutes / count). His own work blocks count against the minutes.
    public static let maxBlocks = 6
    /// Tracks per top-level run (they run in parallel).
    public static let tracksPerTopRun = 4
    /// Bump when prompts or rules change in a way that should drop every cached list.
    public static let version = "bids-1"

    // MARK: Priorities

    public static let prioritiesTemplate = """
    # Priorities

    What matters most right now, in your own words. Every level of the day plan reads this: the goals, the tracks and
    the calendar planner. Edit it any time; Automate also adds lines when you say things like "focus garden this week".
    Newest first. Date lines that are about a week or a deadline ("this week", "until Dec 2"), so old ones can be dropped.

    ## Standing
    - (example) School first on weekdays: nothing due is allowed to slip.

    ## This week
    - (example) 2026-11-19: focus garden launch prep after classes.

    ## Not now
    - (example) Novel waits until after finals.
    """

    // MARK: Candidates

    /// A task a goal could put on its list.
    public struct Candidate: Hashable, Sendable {
        public var address: String
        public var title: String
        public var minutes: Int
        public var kind: Effort.Kind
        public var due: Date?
        public var dueText: String?
        public var inProgress: Bool
        /// Candidate tasks it has to come after (addresses).
        public var after: [String]
        public var note: String?
    }

    /// A goal (or track) that gets a list.
    public struct Node: Sendable {
        public var address: NodeAddress
        public var title: String
        public var depth: Int
        public var trackId: String
        public var isTop: Bool { depth == 0 }
        /// Its own open tasks.
        public var candidates: [Candidate]
        /// Its goals with open work (addresses), in file order.
        public var parts: [String]
        public var rule: GoalRule
        public var dueText: String?
        public var why: String?
        public var key: String
        /// Some task under it can go on a list.
        public var hasWork: Bool
    }

    static func sha(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// How urgent a due is, by day (so a cached list is redone only when that changes, not every morning).
    static func urgency(_ due: Date?, now: Date, cal: Calendar) -> String {
        guard let due else { return "none" }
        if due < now { return "overdue" }
        let today = cal.startOfDay(for: now)
        let days = cal.dateComponents([.day], from: today, to: cal.startOfDay(for: due)).day ?? 99
        switch days {
        case ...0: return "today"
        case 1: return "tomorrow"
        case 2...7: return "week"
        case 8...21: return "soon"
        default: return "later"
        }
    }

    static func dueNote(_ due: Date?, text: String?, now: Date, cal: Calendar) -> String? {
        guard let due else { return nil }
        let day = due.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let time = Tracks.hasTime(text) ? " " + due.formatted(date: .omitted, time: .shortened) : ""
        switch urgency(due, now: now, cal: cal) {
        case "overdue":
            let d = cal.dateComponents([.day], from: cal.startOfDay(for: due), to: cal.startOfDay(for: now)).day ?? 0
            return "OVERDUE (was due \(day)\(time)\(d > 0 ? ", \(d) d ago" : ""))"
        case "today": return "due TODAY\(time)"
        case "tomorrow": return "due tomorrow (\(day)\(time))"
        default: return "due \(day)\(time)"
        }
    }

    /// Every goal with open work, children before parents, each with its candidates and cache key.
    /// - plannedBusyIds: tasks already on the calendar (a future or running block): not candidates.
    public static func nodes(tracks: [Track], events: [CalendarEvent], now: Date, notesDir: URL?, priorities: String,
                             skip: Set<String> = [], calendar cal: Calendar = .current) -> [Node] {
        let prioritiesHash = sha(priorities)
        var out: [Node] = []
        for t in tracks where t.group != "parked" {
            let holds = Tracks.holds(t, in: tracks, now: now, calendar: cal)
            // Tasks that can go on a list at all (open, his, not held except by `after` on other such tasks).
            var eligible: [String: (TrackNode, [String])] = [:]
            var afterOnly: [String: [String]] = [:]
            func collect(_ n: TrackNode, _ path: [String]) {
                guard !Tracks.isComplete(n), !n.isDropped else { return }
                if !path.isEmpty, n.isCheckable {
                    let a = NodeAddress(track: t.id, path: path).description
                    let parentHeld = path.count > 1 && holds[Array(path.dropLast())] != nil
                    guard n.owner == "me", !parentHeld, !skip.contains(a) else { return }
                    if let p = n.plannedEvent, p.end > now { return }
                    if n.plannedEvent != nil { return } // its block passed: "Did you do it?" asks first
                    let e = Scheduler.effort(n, events: events)
                    guard e.kind != .moment else { return }
                    switch n.status {
                    case .waiting, .blocked:
                        if Tracks.hold(n, trackId: t.id, in: tracks, now: now, calendar: cal) != nil { return }
                    default: break
                    }
                    // Only `after` can hold it now: allowed when every open `after` is itself a task that can be done.
                    let refs = n.after.compactMap { ref -> String? in
                        guard let r = Tracks.resolve(ref, trackId: t.id, in: tracks), let b = tracks.node(at: r) else { return nil }
                        return Tracks.isComplete(b) || b.isDropped ? nil : r.description
                    }
                    eligible[a] = (n, refs)
                    if !refs.isEmpty { afterOnly[a] = refs }
                    return
                }
                for c in n.children { collect(c, path + [c.id]) }
            }
            collect(t.root, [])
            // Drop tasks whose `after` isn't eligible (transitively).
            var changed = true
            while changed {
                changed = false
                for (a, refs) in afterOnly where eligible[a] != nil && refs.contains(where: { eligible[$0] == nil }) {
                    eligible[a] = nil
                    changed = true
                }
            }

            func notesSig(_ path: [String]) -> String {
                guard let notesDir else { return "" }
                return String(NodeNotes.size(at: NodeAddress(track: t.id, path: path), in: notesDir))
            }
            func lastNote(_ path: [String]) -> String? {
                guard let notesDir else { return nil }
                guard let e = NodeNotes.entries(at: NodeAddress(track: t.id, path: path), in: notesDir).last else { return nil }
                let line = e.body.split(separator: "\n").map(String.init).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
                return line.isEmpty ? nil : String(line.prefix(140))
            }

            /// Returns (key, hasWork) and appends the node (post-order) when it's an open goal.
            @discardableResult
            func visit(_ n: TrackNode, _ path: [String]) -> (String, Bool) {
                guard !Tracks.isComplete(n), !n.isDropped else { return ("x", false) }
                let a = NodeAddress(track: t.id, path: path)
                let held = !path.isEmpty && holds[path] != nil
                var parts: [String] = []
                var cands: [Candidate] = []
                var sig = [version, a.description, n.title, n.rule.label(parts: 0), n.due ?? "", n.why ?? "",
                           urgency(Tracks.dueDate(n.due, calendar: cal), now: now, cal: cal), held ? "held" : "", notesSig(path)]
                if path.isEmpty { sig += [t.goalDate ?? "", t.standing, t.vision] }
                var hasWork = false
                for c in n.children {
                    let cp = path + [c.id]
                    let ca = NodeAddress(track: t.id, path: cp).description
                    if c.isCheckable {
                        if let (node, refs) = eligible[ca], !held {
                            let e = Scheduler.effort(node, events: events)
                            let due = Tracks.dueDate(node.due, calendar: cal)
                            cands.append(Candidate(address: ca, title: node.title, minutes: e.minutes, kind: e.kind, due: due,
                                                   dueText: node.due, inProgress: node.status == .inProgress, after: refs,
                                                   note: lastNote(cp)))
                            sig.append(["t", ca, node.title, "\(e.minutes)", e.kind.rawValue, node.due ?? "",
                                        urgency(due, now: now, cal: cal), node.status == .inProgress ? "ip" : "",
                                        refs.joined(separator: ","), notesSig(cp)].joined(separator: "|"))
                            hasWork = true
                        } else {
                            sig.append("t|\(ca)|off|\(c.done)|\(c.status.label ?? "")")
                        }
                    } else {
                        let (k, w) = visit(c, cp)
                        sig.append("g|\(ca)|\(k)")
                        if w && !held { parts.append(ca); hasWork = true }
                    }
                }
                // Goals above the lowest level weigh the parts against each other: the priorities count there.
                if !parts.isEmpty || path.isEmpty { sig.append("p|" + prioritiesHash) }
                let key = sha(sig.joined(separator: "\n"))
                if hasWork || path.isEmpty {
                    out.append(Node(address: a, title: path.isEmpty ? t.name : n.title, depth: path.count, trackId: t.id,
                                    candidates: cands, parts: parts, rule: n.rule, dueText: path.isEmpty ? t.goalDate : n.due,
                                    why: path.isEmpty ? t.vision : n.why, key: key, hasWork: hasWork))
                }
                return (key, hasWork)
            }
            visit(t.root, [])
        }
        return out
    }

    // MARK: Prompts

    static func candidateLine(_ c: Candidate, now: Date, cal: Calendar) -> String {
        var bits = ["`\(c.address)` \"\(c.title)\"", "\(c.minutes) min", c.kind.rawValue]
        if let d = dueNote(c.due, text: c.dueText, now: now, cal: cal) { bits.append(d) }
        if c.inProgress { bits.append("in progress") }
        if !c.after.isEmpty { bits.append("after " + c.after.map { "`\($0)`" }.joined(separator: ", ")) }
        var s = "- " + bits.joined(separator: " · ")
        if let n = c.note { s += "\n  last note: " + n.replacingOccurrences(of: "\n", with: " ") }
        return s
    }

    static func listLines(_ bid: NodeBid) -> String {
        bid.items.isEmpty ? "  (nothing today)" : bid.items.enumerated().map { i, it in
            "  \(i + 1). `\(it.task)` \"\(it.title)\" \(it.minutes) min: \(it.reason)"
        }.joined(separator: "\n")
    }

    static func goalHeader(_ n: Node, tracks: [Track], now: Date, cal: Calendar) -> String {
        var h = "### `\(n.address)` \"\(n.title)\""
        let parts = n.parts.count + n.candidates.count
        if n.rule != .all { h += " (needs \(n.rule.label(parts: parts)): pick the most promising, not all)" }
        if let d = dueNote(Tracks.dueDate(n.dueText, calendar: cal), text: n.dueText, now: now, cal: cal) { h += " · goal " + d }
        if n.isTop, let t = tracks.first(where: { $0.id == n.trackId }) {
            if !t.vision.isEmpty { h += "\nVision: " + t.vision.prefix(300) }
            if !t.standing.isEmpty { h += "\nStanding: " + t.standing.prefix(300) }
        } else if let w = n.why, !w.isEmpty {
            h += "\nWhy: " + w.prefix(200)
        }
        return h
    }

    static let replyShape = """
    Reply with ONLY this JSON (no prose, no code fence):
    {"bids": {"<goal address>": [{"task": "<task address>", "minutes": 60, "reason": "<one line, at most 14 words>"}]}}
    """

    static func rules(day: String) -> String {
        """
        For each goal, list what it wants done on \(day) if that whole day (\(dayMinutes) min of work) were given to it \
        alone: tasks in the order it would do them, how many minutes of each (at most the task's minutes; part of a big \
        task is fine), and why, in one short line. Rules:
        - A goal picks only from its own tasks and from its parts' lists (copy each "task" address exactly). Items \
        from a part keep that part's minutes or fewer.
        - Overdue and due-today work first unless it's truly moot; then what's due soonest, what unblocks other work, \
        what's in progress, then what the priorities favour.
        - Never put a task before a task it's "after".
        - The list adds up to at most \(dayMinutes) min. Leave out what isn't worth doing that day.
        - If the priorities say nothing about this area, reason from the goal itself: its due, its why, what's left.
        """
    }

    /// The haiku run for one track: everything below the track that changed, bottom-up in one reply.
    public static func lowPrompt(track: Track, stale: [Node], known: [String: NodeBid], tracks: [Track], priorities: String,
                                 day: String, now: Date, calendar cal: Calendar = .current) -> String {
        let staleSet = Set(stale.map(\.address.description))
        let goals = stale.map { n -> String in
            var s = goalHeader(n, tracks: tracks, now: now, cal: cal)
            if !n.candidates.isEmpty {
                s += "\nIts tasks:\n" + n.candidates.map { candidateLine($0, now: now, cal: cal) }.joined(separator: "\n")
            }
            for p in n.parts {
                if staleSet.contains(p) {
                    s += "\nPart `\(p)`: (your list for it, above)"
                } else if let b = known[p] {
                    s += "\nPart `\(p)` \"\(b.title)\" wants:\n" + listLines(b)
                }
            }
            return s
        }
        return """
        Day planning for Automate, track "\(track.name)". \(rules(day: day))

        Priorities (\(UserName.name)'s own words):
        \(priorities.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(none written)" : priorities)

        Goals, bottom-up (a goal's parts come before it; decide each in this order):

        \(goals.joined(separator: "\n\n"))

        \(replyShape)
        """
    }

    /// The sonnet run for a few tracks: each track's list from its parts' lists and its own tasks.
    public static func topPrompt(tops: [Node], known: [String: NodeBid], tracks: [Track], priorities: String, day: String,
                                 now: Date, calendar cal: Calendar = .current) -> String {
        let goals = tops.map { n -> String in
            var s = goalHeader(n, tracks: tracks, now: now, cal: cal)
            if !n.candidates.isEmpty {
                s += "\nIts own tasks:\n" + n.candidates.map { candidateLine($0, now: now, cal: cal) }.joined(separator: "\n")
            }
            for p in n.parts { if let b = known[p] { s += "\nPart `\(p)` \"\(b.title)\" wants:\n" + listLines(b) } }
            return s
        }
        return """
        Day planning for Automate, track level. Each track below is one of \(UserName.name)'s big goals. \(rules(day: day))
        Think as the track: which of its parts moves it furthest that day, given its goal date and standing.

        Priorities (\(UserName.name)'s own words):
        \(priorities.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(none written)" : priorities)

        \(goals.joined(separator: "\n\n"))

        \(replyShape)
        """
    }

    public static var system: String { """
    You are one step of Automate's day planner. You only reason and reply with JSON; there are no tools. Be concrete \
    and decisive. \(UserName.Name) wants every one of their tracks to move as far as it can.
    """ }

    // MARK: Parsing and checking

    /// The JSON object in a reply (the outermost {...}).
    public static func jsonObject(_ text: String) -> [String: Any]? {
        guard let s = text.firstIndex(of: "{"), let e = text.lastIndex(of: "}"), s < e else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[s...e].utf8)) as? [String: Any]
    }

    struct RawItem { var task: String; var minutes: Int; var reason: String }

    static func rawBids(_ text: String?) -> [String: [RawItem]] {
        guard let text, let o = jsonObject(text), let bids = o["bids"] as? [String: Any] else { return [:] }
        var out: [String: [RawItem]] = [:]
        for (k, v) in bids {
            guard let arr = v as? [[String: Any]] else { continue }
            out[k.trimmingCharacters(in: CharacterSet(charactersIn: "` "))] = arr.compactMap { o in
                guard let t = o["task"] as? String else { return nil }
                let m = (o["minutes"] as? NSNumber)?.intValue ?? Int(o["minutes"] as? String ?? "") ?? 0
                return RawItem(task: t.trimmingCharacters(in: CharacterSet(charactersIn: "` ")), minutes: m,
                               reason: (o["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return out
    }

    /// A model's list, checked: only its own tasks and its parts' items, no repeats, minutes within bounds, `after`
    /// order kept, at most a day. Items picked from a part carry that part's reason in their chain.
    static func checked(_ raw: [RawItem], node n: Node, known: [String: NodeBid]) -> [BidItem] {
        var allowed: [String: (title: String, max: Int, chain: [BidReason])] = [:]
        for c in n.candidates { allowed[c.address] = (c.title, c.minutes, []) }
        for p in n.parts {
            guard let b = known[p] else { continue }
            for it in b.items where allowed[it.task] == nil {
                allowed[it.task] = (it.title, it.minutes, it.chain + [BidReason(address: b.address, title: b.title, reason: it.reason)])
            }
        }
        let afters = Dictionary(n.candidates.map { ($0.address, $0.after) }, uniquingKeysWith: { a, _ in a })
        var out: [BidItem] = []
        var total = 0
        for r in raw {
            guard let a = allowed[r.task], !out.contains(where: { $0.task == r.task }) else { continue }
            let m = max(15, min(r.minutes > 0 ? r.minutes : a.max, a.max))
            guard total + m <= dayMinutes || out.isEmpty else { break }
            out.append(BidItem(task: r.task, title: a.title, minutes: m, reason: r.reason.isEmpty ? "picked by this goal" : String(r.reason.prefix(160)),
                               chain: a.chain))
            total += m
        }
        // `after`: a task comes after what it waits on when both are listed.
        for _ in 0..<out.count {
            var moved = false
            for (i, it) in out.enumerated() {
                if let j = (afters[it.task] ?? []).compactMap({ ref in out.firstIndex { $0.task == ref } }).max(), j > i {
                    out.insert(out.remove(at: i), at: j)
                    moved = true
                    break
                }
            }
            if !moved { break }
        }
        return out
    }

    /// The list without a model: own tasks that are in progress, overdue or due within a day first; then the rest of
    /// its own tasks (by due) and its parts' lists taking turns, each in its own order.
    static func ruleList(_ n: Node, known: [String: NodeBid], now: Date, cal: Calendar) -> [BidItem] {
        let soon = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now))!
        let own = n.candidates.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.inProgress != y.inProgress { return x.inProgress }
            return (x.due ?? .distantFuture, a.offset) < (y.due ?? .distantFuture, b.offset)
        }.map(\.element)
        func raw(_ c: Candidate) -> RawItem {
            RawItem(task: c.address, minutes: c.minutes,
                    reason: dueNote(c.due, text: c.dueText, now: now, cal: cal) ?? (c.inProgress ? "in progress" : "next open task"))
        }
        let urgent = own.filter { $0.inProgress || ($0.due.map { $0 < soon } ?? false) }
        var queues: [[RawItem]] = [own.filter { !urgent.contains($0) }.map(raw)]
        for p in n.parts { if let b = known[p] { queues.append(b.items.map { RawItem(task: $0.task, minutes: $0.minutes, reason: $0.reason) }) } }
        var order = urgent.map(raw)
        let longest = queues.map(\.count).max() ?? 0
        for i in 0..<longest { for q in queues where i < q.count { order.append(q[i]) } }
        return checked(order, node: n, known: known)
    }

    /// Nothing to choose: no work, or one task and no parts, or one part and no tasks (its list passes up).
    static func needsNoRun(_ n: Node, known: [String: NodeBid]) -> Bool {
        if !n.hasWork { return true }
        if n.parts.isEmpty && n.candidates.count <= 1 { return true }
        if n.candidates.isEmpty && n.parts.count == 1 && !n.isTop { return true }
        return false
    }

    // MARK: The whole re-plan

    public struct Input: Sendable {
        public var tracks: [Track]
        public var events: [CalendarEvent]
        public var rules: SchedulerRules
        public var now: Date
        /// The day to plan (any time on it).
        public var day: Date
        public var priorities: String
        public var notesDir: URL?
        public var skip: Set<String>
        /// Blocks of tasks already planned but not (yet) on the cached calendar.
        public var plannedBusy: [(Date, Date)]
        public var calendar: Calendar
        /// Which of his events the planner may replace, which are slots to fill, the rest fixed.
        public var roles: CalendarRoles
        public init(tracks: [Track], events: [CalendarEvent], rules: SchedulerRules, now: Date, day: Date, priorities: String,
                    notesDir: URL?, skip: Set<String> = [], plannedBusy: [(Date, Date)] = [], calendar: Calendar = .current,
                    roles: CalendarRoles = CalendarRoles()) {
            self.tracks = tracks; self.events = events; self.rules = rules; self.now = now; self.day = day
            self.priorities = priorities; self.notesDir = notesDir; self.skip = skip; self.plannedBusy = plannedBusy
            self.calendar = calendar; self.roles = roles
        }
    }

    static func dayLabel(_ d: Date) -> String { d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) }

    /// Bid bottom-up (changed goals only), then plan the day. Returns the new cache (bids + plan).
    public static func replan(_ input: Input, cache: BidCache, runner: @escaping BidRunner,
                              progress: (@Sendable (String) -> Void)? = nil) async -> BidCache {
        let started = Date()
        let cal = input.calendar
        let now = input.now
        let dayText = dayLabel(input.day)
        var stats = ReplanStats()
        let all = nodes(tracks: input.tracks, events: input.events, now: now, notesDir: input.notesDir,
                        priorities: input.priorities, skip: input.skip, calendar: cal)
        stats.nodes = all.filter(\.hasWork).count
        var known: [String: NodeBid] = [:]
        var stale: [Node] = []
        for n in all {
            if let b = cache.bids[n.address.description], b.key == n.key { known[b.address] = b; stats.cached += n.hasWork ? 1 : 0 }
            else { stale.append(n) }
        }
        let collector = StatCollector()

        /// Settle stale nodes in post-order from a run's raw lists (nil = no run: rule lists).
        func settle(_ nodes: [Node], raw: [String: [RawItem]], source: String) -> [NodeBid] {
            var made: [NodeBid] = []
            for n in nodes {
                let a = n.address.description
                var items: [BidItem]
                var src = source
                if needsNoRun(n, known: known) {
                    items = ruleList(n, known: known, now: now, cal: cal)
                    src = "rule"
                } else if let r = raw[a], !r.isEmpty || source != "fallback" {
                    items = checked(r, node: n, known: known)
                    if items.isEmpty && !r.isEmpty { items = ruleList(n, known: known, now: now, cal: cal); src = "fallback" }
                } else {
                    items = ruleList(n, known: known, now: now, cal: cal)
                    src = "fallback"
                }
                let b = NodeBid(address: a, title: n.title, key: n.key, items: items, depth: n.depth, source: src, madeAt: now)
                known[a] = b
                made.append(b)
            }
            return made
        }

        // 1. Below the tracks: one haiku run per track, in parallel.
        let lows = Dictionary(grouping: stale.filter { !$0.isTop }, by: \.trackId)
        var lowRuns: [(String, [Node], BidRun?)] = []
        for (tid, nodes) in lows {
            guard let t = input.tracks.first(where: { $0.id == tid }) else { continue }
            let needRun = nodes.filter { !needsNoRun($0, known: known) }
            let run = needRun.isEmpty ? nil : BidRun(kind: .low, model: "haiku", label: "goals: \(t.name)",
                                                     prompt: lowPrompt(track: t, stale: nodes.filter(\.hasWork), known: known,
                                                                       tracks: input.tracks, priorities: input.priorities,
                                                                       day: dayText, now: now, calendar: cal),
                                                     system: system)
            lowRuns.append((tid, nodes, run))
        }
        progress?("Asking \(lowRuns.filter { $0.2 != nil }.count) tracks' goals…")
        let lowResults = await withTaskGroup(of: (String, BidRunResult?).self) { group -> [String: BidRunResult?] in
            for (tid, _, run) in lowRuns {
                group.addTask {
                    guard let run else { return (tid, nil) }
                    let t0 = Date()
                    let r = await runner(run)
                    await collector.add(RunStat(label: run.label, model: run.model, seconds: Date().timeIntervalSince(t0),
                                                costUSD: r.costUSD, ok: r.text != nil && r.error == nil, error: r.error))
                    return (tid, r)
                }
            }
            var out: [String: BidRunResult?] = [:]
            for await (tid, r) in group { out[tid] = r }
            return out
        }
        for (tid, nodes, run) in lowRuns.sorted(by: { $0.0 < $1.0 }) {
            let r = lowResults[tid] ?? nil
            let ok = r?.text != nil && r?.error == nil
            let made = settle(nodes, raw: rawBids(r?.text), source: run == nil ? "rule" : (ok ? "haiku" : "fallback"))
            stats.rebid += made.filter { $0.source != "rule" }.count
            stats.ruled += made.filter { $0.source == "rule" && !$0.items.isEmpty }.count
        }

        // 2. The tracks: sonnet, a few per run, in parallel.
        let tops = stale.filter(\.isTop)
        let topNeed = tops.filter { !needsNoRun($0, known: known) }
        let chunks = stride(from: 0, to: topNeed.count, by: tracksPerTopRun).map { Array(topNeed[$0..<min($0 + tracksPerTopRun, topNeed.count)]) }
        if !chunks.isEmpty { progress?("Asking \(topNeed.count) tracks…") }
        let knownNow = known
        let topResults = await withTaskGroup(of: (Int, BidRunResult).self) { group -> [Int: BidRunResult] in
            for (i, chunk) in chunks.enumerated() {
                let run = BidRun(kind: .top, model: "sonnet", label: "tracks: " + chunk.map(\.title).joined(separator: ", "),
                                 prompt: topPrompt(tops: chunk, known: knownNow, tracks: input.tracks, priorities: input.priorities,
                                                   day: dayText, now: now, calendar: cal), system: system)
                group.addTask {
                    let t0 = Date()
                    let r = await runner(run)
                    await collector.add(RunStat(label: run.label, model: run.model, seconds: Date().timeIntervalSince(t0),
                                                costUSD: r.costUSD, ok: r.text != nil && r.error == nil, error: r.error))
                    return (i, r)
                }
            }
            var out: [Int: BidRunResult] = [:]
            for await (i, r) in group { out[i] = r }
            return out
        }
        var topRaw: [String: [RawItem]] = [:]
        var topOK = true
        for (i, _) in chunks.enumerated() {
            let r = topResults[i]
            if r?.text == nil || r?.error != nil { topOK = false }
            topRaw.merge(rawBids(r?.text)) { a, _ in a }
        }
        let madeTops = settle(tops, raw: topRaw, source: topOK ? "sonnet" : "fallback")
        stats.rebid += madeTops.filter { $0.source != "rule" }.count
        stats.ruled += madeTops.filter { $0.source == "rule" && !$0.items.isEmpty }.count

        // Only lists for goals that still exist.
        var next = cache
        next.bids = Dictionary(all.compactMap { n in known[n.address.description].map { (n.address.description, $0) } },
                               uniquingKeysWith: { a, _ in a })

        // 3. The calendar.
        progress?("Planning \(dayText)…")
        let trackBids = all.filter(\.isTop).compactMap { known[$0.address.description] }
        var planInput = PlannerInput(input: input, trackBids: trackBids)
        planInput.rulesText = plannerRulesText(input)
        let pkey = planInput.key
        var plan: BidPlan
        if let old = cache.plan, old.key == pkey {
            plan = old
            stats.plannerReused = true
        } else {
            let run = BidRun(kind: .planner, model: "sonnet", label: "calendar: " + dayText, prompt: plannerPrompt(planInput),
                             system: system)
            let t0 = Date()
            let r = trackBids.allSatisfy(\.items.isEmpty) ? BidRunResult(text: "{\"blocks\": []}") : await runner(run)
            if !trackBids.allSatisfy(\.items.isEmpty) {
                await collector.add(RunStat(label: run.label, model: run.model, seconds: Date().timeIntervalSince(t0),
                                            costUSD: r.costUSD, ok: r.text != nil && r.error == nil, error: r.error))
            }
            plan = makePlan(planInput, reply: r.text, ok: r.text != nil && r.error == nil)
        }
        stats.runs = await collector.all
        stats.seconds = Date().timeIntervalSince(started)
        plan.stats = stats
        next.plan = plan
        return next
    }

    actor StatCollector {
        var all: [RunStat] = []
        func add(_ s: RunStat) { all.append(s) }
    }

    // MARK: The planner

    /// One of his events the planner may take over (a one-off study/to-do block or one Automate made).
    public struct Replaceable: Sendable {
        public var event: CalendarEvent
        /// The task it holds (its linked task), if any.
        public var task: String?
        public var taskTitle: String?
    }

    /// One of his standing slots ("garden", "Applications"): filled with that track's tasks, never deleted.
    public struct Container: Sendable {
        public var event: CalendarEvent
        public var trackId: String
        /// Its time minus other events in it, within the day's limits.
        public var free: [(Date, Date)]
    }

    public struct PlannerInput: Sendable {
        public var input: Input
        public var trackBids: [NodeBid]
        public var rulesText = ""

        var cal: Calendar { input.calendar }
        var dayStart: Date { cal.startOfDay(for: input.day) }
        /// Sun–Thu nights: nothing past midnight (his sleep reset). Fri/Sat: the window's end.
        public var isWeekendNight: Bool { input.rules.weekendDays.contains(cal.component(.weekday, from: input.day)) }
        public var wake: Date { Scheduler.window(input.day, input.rules, cal).0 }
        /// The latest any block may end: the wind-down, and on weekday nights midnight.
        public var dayLimit: Date {
            let (_, we) = Scheduler.window(input.day, input.rules, cal)
            let wind = we.addingTimeInterval(TimeInterval(-windDown * 60))
            return isWeekendNight ? wind : min(wind, cal.date(byAdding: .day, value: 1, to: dayStart)!)
        }
        /// Busy, timed events on the day (any role).
        var dayEvents: [CalendarEvent] {
            let (ws, we) = Scheduler.window(input.day, input.rules, cal)
            let from = min(ws, dayStart), to = max(we, cal.date(byAdding: .day, value: 1, to: dayStart)!)
            return input.events.filter { $0.isBusy && !$0.allDay && $0.end > from && $0.start < to }.sorted { $0.start < $1.start }
        }
        var taskByEvent: [String: (String, String)] {
            var out: [String: (String, String)] = [:]
            for t in input.tracks {
                func walk(_ n: TrackNode, _ path: [String]) {
                    if let p = n.plannedEvent, !path.isEmpty, !Tracks.isComplete(n), !n.isDropped {
                        out[p.id] = (NodeAddress(track: t.id, path: path).description, n.title)
                    }
                    for c in n.children { walk(c, path + [c.id]) }
                }
                walk(t.root, [])
            }
            return out
        }
        public var replaceable: [Replaceable] {
            let tasks = taskByEvent
            return dayEvents.filter { input.roles.role(of: $0, tracks: input.tracks) == .replaceable && $0.end > input.now }
                .map { Replaceable(event: $0, task: tasks[$0.id]?.0, taskTitle: tasks[$0.id]?.1) }
        }
        public var containers: [Container] {
            let limit = dayLimit, earliest = max(wake, Scheduler.roundUp(input.now))
            let others = dayEvents
            return dayEvents.compactMap { e in
                guard case let .container(track) = input.roles.role(of: e, tracks: input.tracks) else { return nil }
                var free = [(max(e.start, earliest), min(e.end, limit))].filter { $0.1.timeIntervalSince($0.0) >= 15 * 60 }
                for o in others where o.id != e.id && o.end > e.start && o.start < e.end {
                    free = free.flatMap { fs, fe -> [(Date, Date)] in
                        guard o.end > fs && o.start < fe else { return [(fs, fe)] }
                        return [(fs, o.start), (o.end, fe)].filter { $0.1.timeIntervalSince($0.0) >= 15 * 60 }
                    }
                }
                return Container(event: e, trackId: track, free: free)
            }
        }
        /// Truly free time: window minus meals, every event ± buffer, the past; ends by `dayLimit`.
        public var free: [(Date, Date)] { freeTime(includingReplaceable: false) }
        /// Free time counting replaceable events as free (where the planner may put blocks).
        public var freeOrReplaceable: [(Date, Date)] { freeTime(includingReplaceable: true) }
        func freeTime(includingReplaceable: Bool) -> [(Date, Date)] {
            var ids = includingReplaceable ? Set(replaceable.map(\.event.id)) : []
            ids.formUnion(dayEvents.filter { input.roles.role(of: $0, tracks: input.tracks) == .parked }.map(\.id))
            let limit = dayLimit
            return Scheduler.freeIntervals(day: input.day, events: input.events.filter { !ids.contains($0.id) }, rules: input.rules,
                                           now: input.now, calendar: cal, extraBusy: input.plannedBusy)
                .compactMap { s, e in let e2 = min(e, limit); return e2.timeIntervalSince(s) >= 15 * 60 ? (s, e2) : nil }
        }
        public var fixed: [CalendarEvent] {
            dayEvents.filter { input.roles.role(of: $0, tracks: input.tracks) == .fixed }
        }
        /// Minutes of work already set aside that day: his fixed work blocks (#school/#tracks). Replaceable blocks count
        /// as used while they're kept (see `place`); his slots aren't counted (they're his own time).
        public var workMinutes: Int {
            fixed.filter(Scheduler.isWorkBlock).reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
        }
        public var replaceableMinutes: Int {
            replaceable.reduce(0) { $0 + Int(min($1.event.end, dayLimit).timeIntervalSince(max($1.event.start, input.now)) / 60) }
        }
        public var capMinutes: Int { max(60, input.rules.productivePerDay - workMinutes) }
        var key: String {
            var parts = [version, DayLog.dayKey(input.day, calendar: input.calendar), sha(input.priorities)]
            parts += trackBids.map { $0.address + ":" + $0.key }
            parts += freeOrReplaceable.map { Scheduler.stamp($0.0) + "-" + Scheduler.stamp($0.1) }
            parts += replaceable.map { "r:" + $0.event.id + ($0.task ?? "") }
            parts += containers.map { "c:" + $0.event.id + $0.trackId }
            parts.append(input.skip.sorted().joined(separator: ","))
            return sha(parts.joined(separator: "\n"))
        }
    }

    static func hm(_ d: Date, _ cal: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    static func plannerRulesText(_ input: Input) -> String {
        let r = input.rules, cal = input.calendar
        let (ws, we) = Scheduler.window(input.day, r, cal)
        let meals = r.meals.map { String(format: "%02d:%02d–%02d:%02d", $0.lowerBound / 60, $0.lowerBound % 60, $0.upperBound / 60, $0.upperBound % 60) }
        let weekend = r.weekendDays.contains(cal.component(.weekday, from: input.day))
        return """
        - Awake window \(hm(ws, cal))–\(hm(we, cal)); sleep from \(hm(we, cal)) to the next morning; wind-down: nothing \
        planned in the last \(windDown) min before sleep.\(weekend ? "" : " Tonight is a school night: no block may run past midnight (his sleep reset).")
        - Meals \(meals.joined(separator: " and ")): never planned over.
        - \(r.buffer) min buffer around events and between your blocks (the free slots below already leave it around events).
        - Deep work (pset, writing, studying, building) in blocks of \(r.deepMin)–\(r.deepMax) min, from \
        \(String(format: "%02d:%02d", r.deepEarliest / 60, r.deepEarliest % 60)) on unless it's overdue; admin \
        (emails, forms) 15–\(r.adminMax) min, any time.
        - At most \(maxBlocks) new blocks.
        """
    }

    public static func plannerPrompt(_ p: PlannerInput) -> String {
        let cal = p.input.calendar
        let fixed = p.fixed.map { e in
            "- \(hm(e.start, cal))–\(hm(e.end, cal)) \(e.title)" + (Scheduler.isWorkBlock(e) ? " (his own work block)" : "")
        }
        let replaceable = p.replaceable.map { r in
            "- \(hm(r.event.start, cal))–\(hm(r.event.end, cal)) \(r.event.title)"
                + (r.task.map { " (holds `\($0)`\(r.taskTitle.map { " \"\($0)\"" } ?? ""))" } ?? "")
        }
        let slots = p.containers.filter { !$0.free.isEmpty }.map { c in
            "- \(hm(c.event.start, cal))–\(hm(c.event.end, cal)) \(c.event.title): only `\(c.trackId)` tasks; usable " +
                c.free.map { "\(hm($0.0, cal))–\(hm($0.1, cal))" }.joined(separator: ", ")
        }
        let free = p.free.map { "- \(hm($0.0, cal))–\(hm($0.1, cal)) (\(Int($0.1.timeIntervalSince($0.0) / 60)) min)" }
        let lists = p.trackBids.filter { !$0.items.isEmpty }.map { b -> String in
            "## \(b.title) (`\(b.address)`)\n" + b.items.enumerated().map { i, it in
                let kind = kindOf(it.task, p.input).rawValue
                var limit = ""
                if let fb = finishBy(it.task, p.input), fb < p.dayLimit {
                    limit = fb <= p.wake ? " [its deadline (\(fb.formatted(.dateTime.weekday(.abbreviated).hour().minute()))) is before this day: don't plan it]"
                        : " [must end by \(hm(fb, cal))]"
                }
                return "\(i + 1). `\(it.task)` \"\(it.title)\" \(it.minutes) min \(kind)\(limit): \(it.reason)"
            }.joined(separator: "\n")
        }
        let work = p.workMinutes
        return """
        Calendar planning for Automate: build \(UserName.name)'s work blocks for \(dayLabel(p.input.day)). Each track below \
        says what it would do if it had the whole day. Choose across them so the most important things move most: \
        overdue and due-soon work first, then what the priorities favour, then spread the rest so no track stalls for \
        long. Give each block a start time inside a free slot, a replaceable block or one of his slots, its minutes (at most the list's minutes), and why it \
        got that slot over the rest in one short line.

        Rules:
        \(p.rulesText.isEmpty ? plannerRulesText(p.input) : p.rulesText)
        - About \(p.capMinutes) min of work blocks at most, counting the replaceable blocks you keep\(work > 0 ? " (he already has \(work) min of fixed work blocks that day)" : ""). Blocks inside his slots don't count.
        - Keep a task's "after" order (it's listed after what it waits on in its track's list).

        Priorities (\(UserName.name)'s own words):
        \(p.input.priorities.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(none written)" : p.input.priorities)

        Fixed events that day (never move or overlap them):
        \(fixed.isEmpty ? "(none)" : fixed.joined(separator: "\n"))

        Free slots:
        \(free.isEmpty ? "(none)" : free.joined(separator: "\n"))

        Replaceable blocks (his one-off study/to-do blocks and blocks Automate made; each already holds a task). They \
        stay as they are unless something more important needs that time: a block you start inside one replaces that \
        whole event (deleted only when he approves; its task goes back to be planned later). A block may replace at \
        most one of them. Don't re-plan a task a replaceable block already holds.
        \(replaceable.isEmpty ? "(none)" : replaceable.joined(separator: "\n"))

        His standing slots (fill them with that track's most important tasks; the slot itself stays):
        \(slots.isEmpty ? "(none)" : slots.joined(separator: "\n"))

        What each track wants:
        \(lists.joined(separator: "\n\n"))

        Reply with ONLY this JSON (no prose, no code fence):
        {"blocks": [{"task": "<task address>", "start": "HH:MM", "minutes": 90, "why": "<one line>"}], \
        "left_out": [{"task": "<task address>", "why": "<one line>"}], "note": "<one line about the day>"}
        """
    }

    static func kindOf(_ task: String, _ input: Input) -> Effort.Kind {
        guard let a = NodeAddress(task), let n = input.tracks.node(at: a) else { return .deep }
        return Scheduler.effort(n, events: input.events).kind
    }

    /// The latest a task's block may end: its due (or the nearest due above it) while that's still ahead; for an overdue
    /// task, the nearest due above it that's still ahead (PS8's questions are overdue, PS8 itself is due Fri 1 PM).
    /// nil = no limit.
    static func finishBy(_ task: String, _ input: Input) -> Date? {
        guard let a = NodeAddress(task), let t = input.tracks.track(for: a) else { return nil }
        if let d = Scheduler.effectiveDue(t, path: a.path, cal: input.calendar), d > input.now { return d }
        return Scheduler.futureDue(t, path: a.path, now: input.now, cal: input.calendar)
    }

    static func overdue(_ task: String, _ input: Input) -> Bool {
        guard let a = NodeAddress(task), let n = input.tracks.node(at: a), let d = Tracks.dueDate(n.due, calendar: input.calendar) else { return false }
        return d < input.now
    }

    /// The planner's reply, checked against real free time (or, without one, the tracks' lists placed in turn).
    static func makePlan(_ p: PlannerInput, reply: String?, ok: Bool) -> BidPlan {
        let cal = p.input.calendar
        let day = cal.startOfDay(for: p.input.day)
        var requests: [(task: String, start: Date?, minutes: Int?, why: String)] = []
        var leftOut: [LeftOut] = []
        var note: String?
        var source = "sonnet"
        let byTask = Dictionary(p.trackBids.flatMap { b in b.items.map { ($0.task, (b, $0)) } }, uniquingKeysWith: { a, _ in a })
        if ok, let o = reply.flatMap(jsonObject) {
            note = (o["note"] as? String).map { String($0.prefix(400)) }
            for b in o["blocks"] as? [[String: Any]] ?? [] {
                guard let t = (b["task"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "` ")) else { continue }
                let m = (b["minutes"] as? NSNumber)?.intValue
                var start: Date?
                if let s = b["start"] as? String {
                    let parts = s.split(separator: ":").compactMap { Int($0) }
                    if parts.count >= 2 {
                        var mins = parts[0] * 60 + parts[1]
                        // Past midnight belongs to this day's evening.
                        let (ws, _) = Scheduler.window(day, p.input.rules, cal)
                        if mins * 60 < Int(ws.timeIntervalSince(day)) - 4 * 3600 { mins += 24 * 60 }
                        start = day.addingTimeInterval(TimeInterval(mins * 60))
                    }
                }
                requests.append((t, start, m, (b["why"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            for l in o["left_out"] as? [[String: Any]] ?? [] {
                guard let t = (l["task"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "` ")), let (_, it) = byTask[t] else { continue }
                leftOut.append(LeftOut(task: t, title: it.title, reason: l["why"] as? String ?? ""))
            }
        } else {
            source = "rule"
            // Without the planner: the tracks take turns, each in its own order.
            let lists = p.trackBids.filter { !$0.items.isEmpty }
            let longest = lists.map(\.items.count).max() ?? 0
            for i in 0..<longest {
                for b in lists where i < b.items.count {
                    requests.append((b.items[i].task, nil, nil, "next on \(b.title)'s list"))
                }
            }
            // Overdue first.
            requests = requests.filter { overdue($0.task, p.input) } + requests.filter { !overdue($0.task, p.input) }
        }
        var (blocks, more) = place(requests, p: p, byTask: byTask, allowReplace: source == "sonnet")
        leftOut = more + leftOut.filter { l in !blocks.contains { $0.task == l.task } && !more.contains { $0.task == l.task } }
        // Track items nobody mentioned.
        let mentioned = Set(blocks.map(\.task) + leftOut.map(\.task))
        for b in p.trackBids { for it in b.items where !mentioned.contains(it.task) && source == "sonnet" {
            leftOut.append(LeftOut(task: it.task, title: it.title, reason: "not picked today"))
        } }
        blocks.sort { $0.start < $1.start }
        return BidPlan(day: DayLog.dayKey(day, calendar: cal), madeAt: p.input.now, blocks: blocks, leftOut: leftOut, note: note,
                       stats: ReplanStats(), key: p.key, source: source)
    }

    /// Put requested blocks into free time: at the asked start when it fits (deep work not before the afternoon unless
    /// overdue, sizes clamped, buffers between blocks), else the nearest start that does; `after` order kept; caps.
    /// With the planner's reply, a block may take over one replaceable event (each at most once) or go inside one of his
    /// slots for its own track; the rule-based fallback only uses truly free time and slots. Nothing ends past
    /// `dayLimit` (midnight on school nights).
    static func place(_ requests: [(task: String, start: Date?, minutes: Int?, why: String)], p: PlannerInput,
                      byTask: [String: (NodeBid, BidItem)], allowReplace: Bool = true) -> ([PlanBlock], [LeftOut]) {
        let r = p.input.rules, cal = p.input.calendar
        let day = cal.startOfDay(for: p.input.day)
        let deepFrom = day.addingTimeInterval(TimeInterval(r.deepEarliest * 60))
        let limit = p.dayLimit
        var free = allowReplace ? p.freeOrReplaceable : p.free
        let replaceable = allowReplace ? p.replaceable : []
        var containers = p.containers
        var claimed = Set<String>()
        var blocks: [PlanBlock] = []
        var left: [LeftOut] = []
        // Replaceable blocks count as used while they're kept.
        var used = allowReplace ? p.replaceableMinutes : 0
        let buffer = TimeInterval(r.buffer * 60)
        func carve(_ list: inout [(Date, Date)], _ i: Int, _ s: Date, _ e: Date) {
            let (fs, fe) = list.remove(at: i)
            let before = (fs, s.addingTimeInterval(-buffer)), after = (Scheduler.roundUp(e.addingTimeInterval(buffer)), fe)
            for part in [after, before] where part.1.timeIntervalSince(part.0) >= 15 * 60 { list.insert(part, at: i) }
            list.sort { $0.0 < $1.0 }
        }
        /// The replaceable events a span overlaps.
        func overlapping(_ s: Date, _ e: Date) -> [Replaceable] { replaceable.filter { $0.event.start < e && $0.event.end > s } }
        let ordered = requests.enumerated().sorted { a, b in
            switch (a.element.start, b.element.start) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        var seen = Set<String>()
        for req in ordered {
            guard !seen.contains(req.task), let (bid, item) = byTask[req.task], let a = NodeAddress(req.task) else { continue }
            seen.insert(req.task)
            let kind = kindOf(req.task, p.input)
            let late = overdue(req.task, p.input)
            var minutes = min(req.minutes ?? item.minutes, item.minutes)
            switch kind {
            // The planner may cut deep work shorter to fit a tight day (30 min at least); without it, the usual minimum.
            case .deep: minutes = min(max(minutes, min(req.minutes == nil ? r.deepMin : 30, item.minutes)), r.deepMax)
            case .admin: minutes = min(max(minutes, 15), r.adminMax)
            default: minutes = min(max(minutes, 15), r.deepMax)
            }
            guard blocks.count < maxBlocks else { left.append(LeftOut(task: req.task, title: item.title, reason: "the day already has \(maxBlocks) new blocks")); continue }
            var earliest = Date.distantPast
            if let node = p.input.tracks.node(at: a) {
                var blocked = false
                for ref in node.after {
                    guard let ra = Tracks.resolve(ref, trackId: a.track, in: p.input.tracks), let rn = p.input.tracks.node(at: ra),
                          !Tracks.isComplete(rn), !rn.isDropped else { continue }
                    if let b = blocks.first(where: { $0.task == ra.description }) { earliest = max(earliest, b.end) } else { blocked = true }
                }
                if blocked { left.append(LeftOut(task: req.task, title: item.title, reason: "waits on a task that isn't planned today")); continue }
            }
            let len = TimeInterval(minutes * 60)
            let deadline = finishBy(req.task, p.input)
            if let deadline, deadline <= max(p.wake, p.input.now) {
                left.append(LeftOut(task: req.task, title: item.title,
                                    reason: "its deadline (\(deadline.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))) is before this day"))
                continue
            }
            let endBy = min(limit, deadline ?? limit)
            // A start in one of his slots for this track: inside the slot (his own time, any hour of it).
            var placed: PlanBlock?
            let why = req.why.isEmpty ? "placed by the planner's rules" : String(req.why.prefix(200))
            let chain = item.chain + [BidReason(address: bid.address, title: bid.title, reason: item.reason),
                                      BidReason(address: "calendar", title: "Calendar", reason: why)]
            func tryContainer(_ want: Date?) -> Bool {
                for (ci, c) in containers.enumerated() where c.trackId == a.track {
                    if let want, !(c.event.start <= want && want < c.event.end) { continue }
                    for (i, (fs, fe)) in c.free.enumerated() {
                        let s = Scheduler.roundUp(max(fs, earliest, want ?? fs))
                        let e = s.addingTimeInterval(len)
                        guard e <= fe, e <= endBy else { continue }
                        carve(&containers[ci].free, i, s, e)
                        placed = PlanBlock(task: req.task, title: item.title, trackId: a.track, start: s, end: e, kind: kind.rawValue,
                                           chain: chain, insideId: c.event.id, inside: c.event.title)
                        return true
                    }
                }
                return false
            }
            if let want = req.start, tryContainer(want) {}
            else {
                var floor = earliest
                if kind == .deep && !late { floor = max(floor, deepFrom) }
                func ok(_ s: Date) -> (Int, Date, Replaceable?)? {
                    let e = s.addingTimeInterval(len)
                    guard e <= endBy, s >= floor, let i = free.firstIndex(where: { $0.0 <= s && e <= $0.1 }) else { return nil }
                    let hit = overlapping(s, e)
                    guard hit.count <= 1, !hit.contains(where: { claimed.contains($0.event.id) }) else { return nil }
                    // Taking over an event means really using its time: at least half of it (or of the block). A nick at
                    // its edge shifts the block instead of deleting the event.
                    if let h = hit.first {
                        // Only the event the planner chose (asked to start in) is ever replaced; a moved block goes into
                        // truly free time.
                        guard let want = req.start, h.event.start <= want, want < h.event.end else { return nil }
                        let overlap = min(e, h.event.end).timeIntervalSince(max(s, h.event.start))
                        guard overlap >= 0.5 * min(h.event.end.timeIntervalSince(h.event.start), len) else { return nil }
                    }
                    let freed = hit.first.map { Int($0.event.end.timeIntervalSince(max($0.event.start, p.input.now)) / 60) } ?? 0
                    guard used + minutes - freed <= p.capMinutes || (blocks.isEmpty && hit.isEmpty) else { return nil }
                    return (i, e, hit.first)
                }
                var chosen: (Int, Date, Date, Replaceable?)?
                if let s0 = req.start.map(Scheduler.roundUp), let (i, e, h) = ok(s0) { chosen = (i, s0, e, h) }
                if chosen == nil {
                    // The nearest start that works (15-min steps), closest to the asked time; else the earliest.
                    let target = req.start
                    var best: (Int, Date, Date, Replaceable?, TimeInterval)?
                    for (fs, fe) in free {
                        var s = Scheduler.roundUp(max(fs, floor))
                        while s.addingTimeInterval(len) <= fe {
                            if let (i, e, h) = ok(s) {
                                let d = target.map { abs(s.timeIntervalSince($0)) } ?? s.timeIntervalSince1970
                                // Without an asked time, truly free time beats replacing something.
                                let cost = d + (target == nil && h != nil ? 1e10 : 0)
                                if best == nil || cost < best!.4 { best = (i, s, e, h, cost) }
                            }
                            s = s.addingTimeInterval(15 * 60)
                        }
                    }
                    if let b = best { chosen = (b.0, b.1, b.2, b.3) }
                }
                if let (i, s, e, hit) = chosen {
                    carve(&free, i, s, e)
                    let moved = req.start.map { abs($0.timeIntervalSince(s)) > 30 * 60 } ?? false
                    if let hit {
                        claimed.insert(hit.event.id)
                        used -= Int(hit.event.end.timeIntervalSince(max(hit.event.start, p.input.now)) / 60)
                    }
                    used += minutes
                    var chain2 = chain
                    if moved, let want = req.start {
                        chain2[chain2.count - 1].reason += " (asked for \(hm(want, cal)); moved: that time wasn't free under the rules)"
                    }
                    placed = PlanBlock(task: req.task, title: item.title, trackId: a.track, start: s, end: e, kind: kind.rawValue,
                                       chain: chain2, replaces: hit?.event.id, replacesTitle: hit?.event.title)
                } else if tryContainer(nil) {}
            }
            guard let block = placed else {
                left.append(LeftOut(task: req.task, title: item.title,
                                    reason: used + minutes > p.capMinutes ? "the day's work is full (about \(Scheduler.hours(p.capMinutes)))"
                                        : endBy < limit ? "no free \(Scheduler.hours(minutes)) before its deadline (\(hm(endBy, cal)))"
                                        : "no free \(Scheduler.hours(minutes)) slot left that day"))
                continue
            }
            blocks.append(block)
        }
        return (blocks, left)
    }

    // MARK: Showing it

    /// Plan blocks as the scheduler's suggestions (so approving, writing and auto mode work the same).
    public static func suggestions(_ blocks: [PlanBlock], tracks: [Track], calendar cal: Calendar = .current) -> [PlanSuggestion] {
        blocks.compactMap { b in
            guard let a = NodeAddress(b.task), let t = tracks.track(for: a) else { return nil }
            let n = t.node(at: a.path)
            var s = PlanSuggestion(address: b.task, title: b.title, trackId: t.id, trackName: t.name, start: b.start, end: b.end,
                                   effort: Effort(minutes: b.minutes, kind: Effort.Kind(rawValue: b.kind) ?? .deep, guessed: false,
                                                  kindGuessed: false),
                                   why: Scheduler.why(t, path: a.path), deadline: Tracks.dueDate(n?.due, calendar: cal))
            s.overdue = s.deadline.map { $0 < b.start } ?? false
            s.chain = b.chain
            s.replacesEvent = b.replaces
            s.replacesTitle = b.replacesTitle
            s.inside = b.inside
            return s
        }
    }

    /// The day's spine: wake, wind-down, sleep, and meals.
    public struct Spine: Sendable {
        public var wake: Date
        public var windDown: Date
        public var sleep: Date
        public var meals: [(Date, Date)]
    }

    public static func spine(_ day: Date, rules r: SchedulerRules, calendar cal: Calendar = .current) -> Spine {
        let (ws, we) = Scheduler.window(day, r, cal)
        let d = cal.startOfDay(for: day)
        return Spine(wake: ws, windDown: we.addingTimeInterval(TimeInterval(-windDown * 60)), sleep: we,
                     meals: r.meals.map { (d.addingTimeInterval(TimeInterval($0.lowerBound * 60)), d.addingTimeInterval(TimeInterval($0.upperBound * 60))) })
    }

    /// The calendar rule for deleting: one event at a time; a recurring event only that day's instance.
    public static let deleteRule = "Delete calendar events one at a time, by their own event id; for a recurring event delete only that day's instance (its instance id), never the whole series."

    /// "PS9 (due Mon) ← Algorithms › Problem sets: biggest gap ← Algorithms: … ← Calendar: …", one link per line.
    public static func chainLines(_ chain: [BidReason]) -> [String] {
        chain.map { "\($0.title): \($0.reason)" }
    }

    /// For the event description of a written block.
    public static func chainText(_ chain: [BidReason]) -> String {
        chainLines(chain).joined(separator: "\n")
    }

    /// The day to plan now: today while there's still a useful stretch of it left (90 min of free time), else tomorrow.
    public static func planDay(now: Date, events: [CalendarEvent], rules: SchedulerRules, calendar cal: Calendar = .current) -> Date {
        let today = cal.startOfDay(for: now)
        let free = Scheduler.freeIntervals(day: today, events: events, rules: rules, now: now, calendar: cal)
            .reduce(0) { $0 + Int($1.1.timeIntervalSince($1.0) / 60) }
        return free >= 90 ? today : cal.date(byAdding: .day, value: 1, to: today)!
    }

    /// Plan blocks that still make sense now: in the future (or under way), the task still open and not planned
    /// elsewhere, not skipped, and not overlapping an event that appeared since.
    public static func live(_ plan: BidPlan, tracks: [Track], events: [CalendarEvent], now: Date, skip: Set<String>,
                            roles: CalendarRoles = CalendarRoles()) -> [PlanBlock] {
        // Events on parked tracks are free time to the planner, so a block may sit on one.
        let events = events.filter { roles.role(of: $0, tracks: tracks) != .parked }
        return plan.blocks.filter { b in
            guard b.end > now, !skip.contains(b.task), let a = NodeAddress(b.task), let n = tracks.node(at: a),
                  !Tracks.isComplete(n), !n.isDropped, n.plannedEvent == nil else { return false }
            if let r = b.replaces, !events.contains(where: { $0.id == r }) { return false } // it's gone: re-plan
            return !events.contains { $0.id != b.replaces && $0.id != b.insideId && $0.isBusy && !$0.allDay && $0.start < b.end && $0.end > b.start }
        }
    }
}

extension Store {
    public var bidsFile: URL { root.appendingPathComponent("bids.json") }
    public var prioritiesFile: URL { tracksDir.appendingPathComponent("priorities.md") }
    /// Dropped by `Automate --replan` (a track chat, a thread): the app re-plans soon after.
    public var replanRequestFile: URL { tracksDir.appendingPathComponent("replan-request.json") }
    public func loadBids() -> BidCache { read(BidCache.self, from: bidsFile) ?? BidCache() }
    public func saveBids(_ b: BidCache) { write(b, to: bidsFile) }

    /// The priorities file, created from the template when missing.
    public func loadPriorities() -> String {
        if let s = try? String(contentsOf: prioritiesFile, encoding: .utf8) { return s }
        try? FileManager.default.createDirectory(at: tracksDir, withIntermediateDirectories: true)
        try? Bids.prioritiesTemplate.write(to: prioritiesFile, atomically: true, encoding: .utf8)
        return Bids.prioritiesTemplate
    }

    public func loadReplanRequest() -> ReplanRequest? { read(ReplanRequest.self, from: replanRequestFile) }
    @discardableResult
    public func saveReplanRequest(_ r: ReplanRequest) -> Bool {
        write(r, to: replanRequestFile)
        return FileManager.default.fileExists(atPath: replanRequestFile.path)
    }

    public func savePriorities(_ s: String) {
        try? s.write(to: prioritiesFile, atomically: true, encoding: .utf8)
    }
}

/// A re-plan request (`Automate --replan [track…] [--reason "…"]`).
public struct ReplanRequest: Codable, Equatable, Sendable {
    public var tracks: [String]
    public var reason: String
    public var at: Date
    public init(tracks: [String], reason: String, at: Date = Date()) { self.tracks = tracks; self.reason = reason; self.at = at }

    /// Parse the CLI's arguments after `--replan`.
    public static func fromArguments(_ args: [String]) -> ReplanRequest {
        var tracks: [String] = []
        var reason = "asked from the command line"
        var i = 0
        while i < args.count {
            if args[i] == "--reason", i + 1 < args.count { reason = args[i + 1]; i += 2; continue }
            if !args[i].hasPrefix("--") { tracks.append(args[i]) }
            i += 1
        }
        return ReplanRequest(tracks: tracks, reason: reason)
    }
}

/// What the planner may do with each of his events (<data>/tracks/calendar-roles.json): replace a one-off block whose
/// work is already a task (ids listed there, plus every block Automate made), fill a standing slot with its track's
/// tasks (only the titles listed there: "garden", "Applications"), or leave it alone (everything else: classes, gym, wind-down, meetings, deadlines).
public struct CalendarRoles: Codable, Equatable, Sendable {
    public struct Slot: Codable, Equatable, Sendable {
        /// The event's title, matched whole and case-insensitively.
        public var title: String
        public var track: String
        public init(title: String, track: String) { self.title = title; self.track = track }
    }
    /// Events whose title starts with `prefix` (case-insensitive, then a word break) belong to `track`.
    public struct Prefix: Codable, Equatable, Sendable {
        public var prefix: String
        public var track: String
        public init(prefix: String, track: String) { self.prefix = prefix; self.track = track }
    }
    /// `parked`: the event belongs to a parked track (an old plan's block). It's drawn faded, isn't a Now/Next block,
    /// and the planner treats its time as free; nothing ever deletes it without him.
    public enum Role: Equatable, Sendable { case fixed, replaceable, container(track: String), parked }

    /// Event id → the task that holds its work (checked when the id was added).
    public var replaceable: [String: String]
    public var containers: [Slot]
    /// Which track an event is for, by title prefix (listed, never guessed).
    public var tracks: [Prefix]
    public var note: String?
    public init(replaceable: [String: String] = [:], containers: [Slot] = [], tracks: [Prefix] = [], note: String? = nil) {
        self.replaceable = replaceable; self.containers = containers; self.tracks = tracks; self.note = note
    }

    enum CodingKeys: String, CodingKey { case replaceable, containers, tracks, note }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        replaceable = try c.decodeIfPresent([String: String].self, forKey: .replaceable) ?? [:]
        containers = try c.decodeIfPresent([Slot].self, forKey: .containers) ?? []
        tracks = try c.decodeIfPresent([Prefix].self, forKey: .tracks) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// The track an event is for: its Automate link, a listed slot title, or a listed title prefix.
    public func track(of e: CalendarEvent) -> String? {
        if let a = e.trackAddress.flatMap(NodeAddress.init) { return a.track }
        let title = e.title.trimmingCharacters(in: .whitespaces).lowercased()
        if let s = containers.first(where: { $0.title.lowercased() == title }) { return s.track }
        if let r = replaceable[e.id].flatMap(NodeAddress.init) { return r.track }
        return tracks.first { p in
            let pre = p.prefix.trimmingCharacters(in: .whitespaces).lowercased()
            guard !pre.isEmpty, title.hasPrefix(pre) else { return false }
            let rest = title.dropFirst(pre.count)
            return rest.first.map { !$0.isLetter && !$0.isNumber } ?? true
        }?.track
    }

    public func role(of e: CalendarEvent, tracks list: [Track]) -> Role {
        if let t = track(of: e), list.first(where: { $0.id == t })?.group == "parked" { return .parked }
        let title = e.title.trimmingCharacters(in: .whitespaces).lowercased()
        if let s = containers.first(where: { $0.title.lowercased() == title }) { return .container(track: s.track) }
        if replaceable[e.id] != nil { return .replaceable }
        if e.trackAddress != nil { return .replaceable }
        // No guessing from titles: his class meetings are named like their tracks ("Algorithms"), so only listed slots count.
        return .fixed
    }
}

extension Store {
    public var calendarRolesFile: URL { tracksDir.appendingPathComponent("calendar-roles.json") }
    public func loadCalendarRoles() -> CalendarRoles { read(CalendarRoles.self, from: calendarRolesFile) ?? CalendarRoles() }
    public func saveCalendarRoles(_ r: CalendarRoles) { write(r, to: calendarRolesFile) }
}
