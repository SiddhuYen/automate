import Foundation

// MARK: - Ordered JSON

/// A JSON value that keeps object keys in file order and numbers as written, so a file other threads and loops
/// edit by hand can be read, changed in one place and written back without reordering or rewriting the rest.
public indirect enum OrderedJSON: Equatable, Sendable {
    case object([(String, OrderedJSON)])
    case array([OrderedJSON])
    case string(String)
    /// The number exactly as it appears in the file.
    case number(String)
    case bool(Bool)
    case null

    public static func == (a: OrderedJSON, b: OrderedJSON) -> Bool {
        switch (a, b) {
        case let (.object(x), .object(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case let (.array(x), .array(y)): return x == y
        case let (.string(x), .string(y)): return x == y
        case let (.number(x), .number(y)): return x == y
        case let (.bool(x), .bool(y)): return x == y
        case (.null, .null): return true
        default: return false
        }
    }

    public subscript(key: String) -> OrderedJSON? {
        if case let .object(pairs) = self { return pairs.first { $0.0 == key }?.1 }
        return nil
    }

    public var string: String? { if case let .string(s) = self { return s }; return nil }
    public var bool: Bool? { if case let .bool(b) = self { return b }; return nil }
    public var int: Int? {
        if case let .number(n) = self { return Int(n) ?? Double(n).map { Int($0) } }
        return nil
    }
    public var array: [OrderedJSON]? { if case let .array(a) = self { return a }; return nil }

    /// Set `key` (in place if it's there, else appended at the end, so existing keys keep their order).
    public mutating func set(_ key: String, _ value: OrderedJSON) {
        guard case var .object(pairs) = self else { return }
        if let i = pairs.firstIndex(where: { $0.0 == key }) { pairs[i].1 = value } else { pairs.append((key, value)) }
        self = .object(pairs)
    }

    /// Remove `key` (no-op if it isn't there).
    public mutating func remove(_ key: String) {
        guard case var .object(pairs) = self else { return }
        pairs.removeAll { $0.0 == key }
        self = .object(pairs)
    }

    public var double: Double? {
        if case let .number(n) = self { return Double(n) }
        return nil
    }

    public struct ParseError: Error, Equatable, Sendable {
        public var message: String
        public var offset: Int
    }

    public static func parse(_ text: String) throws -> OrderedJSON {
        var p = Parser(bytes: Array(text.utf8))
        p.skipSpace()
        let v = try p.value(depth: 0)
        p.skipSpace()
        guard p.i == p.bytes.count else { throw p.fail("unexpected text after the end") }
        return v
    }

    /// How a file was laid out, so writing it back looks the same.
    public struct Format: Equatable, Sendable {
        /// nil = everything on one line.
        public var indent: String?
        /// Non-ASCII written as \uXXXX (Python's default `ensure_ascii`).
        public var asciiOnly: Bool
        public var trailingNewline: Bool

        public init(indent: String? = "  ", asciiOnly: Bool = false, trailingNewline: Bool = true) {
            self.indent = indent
            self.asciiOnly = asciiOnly
            self.trailingNewline = trailingNewline
        }

        /// Guess the layout from the file's own text.
        public static func detect(_ text: String) -> Format {
            var indent: String?
            if let nl = text.firstIndex(of: "\n") {
                let ws = text[text.index(after: nl)...].prefix { $0 == " " || $0 == "\t" }
                indent = ws.isEmpty ? nil : String(ws)
            }
            return Format(indent: indent,
                          asciiOnly: !text.unicodeScalars.contains { $0.value > 0x7E },
                          trailingNewline: text.hasSuffix("\n"))
        }
    }

    /// Written like Python's `json.dumps(indent=…)`: `"key": value`, one item per line, `[]`/`{}` when empty.
    public func serialized(_ format: Format = Format()) -> String {
        var out = ""
        write(into: &out, level: 0, format)
        if format.trailingNewline { out += "\n" }
        return out
    }

    private func write(into out: inout String, level: Int, _ f: Format) {
        func newline(_ l: Int) {
            if let ind = f.indent { out += "\n" + String(repeating: ind, count: l) }
        }
        switch self {
        case let .object(pairs):
            if pairs.isEmpty { out += "{}"; return }
            out += "{"
            for (n, (k, v)) in pairs.enumerated() {
                if n > 0 { out += f.indent == nil ? ", " : "," }
                newline(level + 1)
                Self.quote(k, into: &out, asciiOnly: f.asciiOnly)
                out += ": "
                v.write(into: &out, level: level + 1, f)
            }
            newline(level)
            out += "}"
        case let .array(items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (n, v) in items.enumerated() {
                if n > 0 { out += f.indent == nil ? ", " : "," }
                newline(level + 1)
                v.write(into: &out, level: level + 1, f)
            }
            newline(level)
            out += "]"
        case let .string(s): Self.quote(s, into: &out, asciiOnly: f.asciiOnly)
        case let .number(n): out += n
        case let .bool(b): out += b ? "true" : "false"
        case .null: out += "null"
        }
    }

    private static func quote(_ s: String, into out: inout String, asciiOnly: Bool) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 || (asciiOnly && u.value > 0x7E) {
                    for unit in String(u).utf16 { out += String(format: "\\u%04x", unit) }
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        func fail(_ message: String) -> ParseError { ParseError(message: message, offset: i) }

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        }

        mutating func expect(_ word: String) throws {
            let w = Array(word.utf8)
            guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else { throw fail("expected \(word)") }
            i += w.count
        }

        mutating func value(depth: Int) throws -> OrderedJSON {
            guard depth < 200 else { throw fail("nested too deeply") }
            guard i < bytes.count else { throw fail("unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var pairs: [(String, OrderedJSON)] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                while true {
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("expected a key") }
                    let k = try string()
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected :") }
                    i += 1
                    skipSpace()
                    pairs.append((k, try value(depth: depth + 1)))
                    skipSpace()
                    guard i < bytes.count else { throw fail("unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                    throw fail("expected , or }")
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [OrderedJSON] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    skipSpace()
                    items.append(try value(depth: depth + 1))
                    skipSpace()
                    guard i < bytes.count else { throw fail("unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    throw fail("expected , or ]")
                }
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            default:
                let start = i
                while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
                let raw = String(decoding: bytes[start..<i], as: UTF8.self)
                guard !raw.isEmpty, Double(raw) != nil else { i = start; throw fail("unexpected character") }
                return .number(raw)
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count, let v = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else {
                throw fail("bad \\u escape")
            }
            i += 4
            return v
        }

        mutating func string() throws -> String {
            i += 1 // opening quote
            var out = [UInt8]()
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: "\"") { i += 1; return String(decoding: out, as: UTF8.self) }
                if b == UInt8(ascii: "\\") {
                    i += 1
                    guard i < bytes.count else { break }
                    let e = bytes[i]
                    i += 1
                    switch e {
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "u"):
                        var code = try hex4()
                        if (0xD800..<0xDC00).contains(code), i + 1 < bytes.count,
                           bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                            i += 2
                            let low = try hex4()
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        }
                        out.append(contentsOf: Array(String(Unicode.Scalar(code).map(Character.init) ?? "\u{FFFD}").utf8))
                    default: out.append(e) // \" \\ \/
                    }
                    continue
                }
                out.append(b)
                i += 1
            }
            throw fail("unterminated string")
        }
    }
}


// MARK: - Tracks

/// How many of a goal's parts it needs.
public enum GoalRule: Hashable, Sendable {
    /// Every part (weighted).
    case all
    /// One part is enough (alternatives: labs, offers, launch channels).
    case any
    /// N of the parts.
    case atLeast(Int)

    init(_ json: OrderedJSON?) {
        switch json {
        case .string(let s)? where s.lowercased() == "any": self = .any
        case .object? : self = .atLeast(max(1, json?["atLeast"]?.int ?? 1))
        default: self = .all
        }
    }

    /// "all 4", "any 1 of 6", "2 of 4".
    public func label(parts n: Int) -> String {
        switch self {
        case .all: return "all \(n)"
        case .any: return "any 1 of \(n)"
        case .atLeast(let k): return "\(k) of \(n)"
        }
    }
}

/// A goal (with parts) or a task (a leaf someone can just do). In a version 1 file each track is a goal needing all
/// its milestones, each milestone a goal needing all its tasks, so both formats share this one tree.
public struct TrackNode: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case goal, task }

    public var id: String
    public var kind: Kind
    public var title: String
    public var rule: GoalRule
    /// Why this part serves its parent.
    public var why: String?
    public var due: String?
    /// Relative weight among its siblings, used when the parent needs all of them.
    public var weight: Double
    /// A task: checked off. A goal: marked done by hand (normally it follows its parts).
    public var done: Bool
    /// Tasks: "me", "claude" or "draft".
    public var owner: String
    /// What to ask Claude in a new thread for this task.
    public var prompt: String?
    /// The thread started for it.
    public var threadId: UUID?
    public var children: [TrackNode]
    /// In progress, waiting on someone, blocked, dropped (default: open).
    public var status: NodeStatus = .open
    /// Addresses of nodes that must be complete first ("after").
    public var after: [String] = []
    /// How Automate can tell it's done on its own (see `Evidence`).
    public var evidence: EvidenceRule?
    /// How it was checked off: "verified" (evidence), "confirmed" (you confirmed inferred evidence); nil = self-reported.
    public var doneBy: String?
    /// What showed it was done ("Canvas: submitted Nov 16").
    public var proof: String?
    /// Partial progress from evidence (0…1, e.g. 37 of 100 installs), filled in by Automate; never in the file.
    public var measured: Double?
    /// Minutes it should take (`me` tasks over 30 min); nil = Automate guesses from the title.
    public var estimate: Int?
    /// `workType`: "deep" | "admin" | "errand" | "social" | "moment" (see `Scheduler`); nil = guessed. (JSON `kind` is
    /// already goal/task.)
    public var workType: String?
    /// The calendar block it's planned in (written by Automate).
    public var plannedEvent: PlannedEvent?
    /// Text an URGENT nudge at its due time (like a reminder).
    public var remind = false
    /// The Gmail draft Automate made for this task (written by Automate).
    public var draft: EmailDraft?
    /// `outcome`: true = a goal only the world closes (won, accepted, paid…), false = not one, nil = guessed from the
    /// title and an evidence rule (see `Tracks.isOutcome`).
    public var outcome: Bool?
    /// Top-level goals: the subfolder of the track's project folder their chat and threads run in (relative;
    /// nil = the goal's id). See `TrackFolders`.
    public var folder: String?

    public init(id: String, kind: Kind = .task, title: String, rule: GoalRule = .all, why: String? = nil,
                due: String? = nil, weight: Double = 1, done: Bool = false, owner: String = "me",
                prompt: String? = nil, threadId: UUID? = nil, children: [TrackNode] = []) {
        self.id = id; self.kind = kind; self.title = title; self.rule = rule; self.why = why; self.due = due
        self.weight = weight; self.done = done; self.owner = owner; self.prompt = prompt; self.threadId = threadId
        self.children = children
    }

    public static func goal(_ id: String, _ title: String, rule: GoalRule = .all, weight: Double = 1, done: Bool = false,
                            due: String? = nil, _ children: [TrackNode]) -> TrackNode {
        TrackNode(id: id, kind: .goal, title: title, rule: rule, due: due, weight: weight, done: done, children: children)
    }

    public static func task(_ id: String, _ title: String, owner: String = "me", due: String? = nil, done: Bool = false,
                            weight: Double = 1, prompt: String? = nil, threadId: UUID? = nil) -> TrackNode {
        TrackNode(id: id, title: title, due: due, weight: weight, done: done, owner: owner, prompt: prompt, threadId: threadId)
    }

    public var isTask: Bool { kind == .task }
    /// Something you check off directly: a task, or a goal with no parts.
    public var isCheckable: Bool { isTask || children.isEmpty }
    /// Claude can do (or draft) it in a thread.
    public var isForClaude: Bool { isTask && (owner == "claude" || owner == "draft") }
    /// Out of play: dropped by hand, or a goal whose path died (see `isAbandoned`).
    public var isDropped: Bool { status == .dropped || isAbandoned }

    /// A goal that can't be reached any more, so it counts as dropped rather than met: every part is dropped, or an
    /// `all` goal lost a part that was its outcome and has nothing open left ("Get the Initech offer" dropped, the
    /// rest done → the Initech path is dead, not 100%). While open parts remain it stays in play, and the dropped
    /// outcome counts as 0 (`lostOutcome`), so it can't reach 100%. Dropping an ordinary step still just skips it.
    /// A goal marked done never is.
    public var isAbandoned: Bool {
        guard !isTask, !done, !children.isEmpty else { return false }
        if children.allSatisfy(\.isDropped) { return true }
        return lostOutcome && children.allSatisfy { $0.isDropped || Tracks.isComplete($0) }
    }

    /// An `all` goal with a dropped part that was its outcome.
    var lostOutcome: Bool { rule == .all && children.contains { $0.isDropped && $0.isOutcomePart } }

    /// A part whose loss kills its `all` goal: `outcome: true`, or (unless `outcome: false`) a task titled with an
    /// outcome word (offer, accepted, hired…) or an outcome goal (Tracks.isOutcome).
    var isOutcomePart: Bool {
        guard isTask else { return Tracks.isOutcome(self) }
        if let o = outcome { return o }
        return Tracks.hasOutcomeWord(title)
    }

    /// The node at this id path below this one ([] = itself).
    public func node(at path: [String]) -> TrackNode? {
        guard let first = path.first else { return self }
        return children.first { $0.id == first }?.node(at: Array(path.dropFirst()))
    }
}

/// One thing the user is working toward (a class, a project, a job hunt): a big goal broken into smaller ones down
/// to tasks, read from `tracks/tracks.json`. Threads and loops write that file; the Tracks page shows it and writes
/// back only what you change there.
public struct Track: Identifiable, Hashable, Sendable {
    public var id: String { root.id }
    /// Short name for lists (v2: `name` if given, else the goal's title).
    public var name: String
    /// "school", "active" or "parked".
    public var group: String
    /// The Automate project name its threads belong in; nil = research thread.
    public var project: String?
    /// The big outcome (v1: `goal`).
    public var vision: String
    public var goalDate: String?
    public var standing: String
    /// 1 = milestones and tasks, 2 = goal tree.
    public var version: Int
    /// Canvas courses whose new assignments are proposed as tasks here (`canvasCourse` on the track).
    public var canvasCourses: [Int] = []
    /// When to look at a parked track again (`revisit`, YYYY-MM-DD).
    public var revisit: String?
    /// The track's own folder inside its project's folder (`folder` on the track, relative; nil = the project folder
    /// itself), so several tracks can share one project. See `TrackFolders`.
    public var folder: String?
    /// The track's own goal: its rule and its parts.
    public var root: TrackNode

    public init(name: String? = nil, group: String = "active", project: String? = nil, vision: String = "",
                goalDate: String? = nil, standing: String = "", version: Int = 2, root: TrackNode) {
        self.name = name ?? root.title; self.group = group; self.project = project; self.vision = vision
        self.goalDate = goalDate; self.standing = standing; self.version = version; self.root = root
    }

    public func node(at path: [String]) -> TrackNode? { root.node(at: path) }
}

/// An open task (or a goal with no parts), as listed in the Today strip, on cards and in the morning text.
public struct TrackItem: Identifiable, Hashable, Sendable {
    public var trackId: String
    /// Ids from below the track's root down to this node.
    public var path: [String]
    public var node: TrackNode
    /// The goal it's part of (nil when it sits right under the track).
    public var parentTitle: String?
    public var due: Date?
    /// Blocked or waiting (only when listed with `includeHeld`).
    public var hold: Hold?

    public init(trackId: String, path: [String], node: TrackNode, parentTitle: String? = nil, due: Date? = nil, hold: Hold? = nil) {
        self.trackId = trackId; self.path = path; self.node = node; self.parentTitle = parentTitle; self.due = due; self.hold = hold
    }

    public var id: String { ([trackId] + path).joined(separator: "/") }
    public var title: String { node.title }
    public var dueText: String? { node.due }
}

/// Where a node stands besides open/done.
public enum NodeStatus: Hashable, Sendable {
    case open
    case inProgress
    /// Waiting on someone (until a date, after which it shows up again).
    case waiting(who: String, until: String?)
    /// Can't move until another node (an address) is done.
    case blocked(by: String)
    /// Not doing it: left out of progress and lists.
    case dropped

    /// "in-progress", "dropped", {"waiting": "Sam", "until": "2026-11-25"}, {"blocked": "docs/pr-27-merged"}.
    public init(_ j: OrderedJSON?) {
        switch j {
        case .string(let s)?:
            switch s.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-") {
            case "in-progress", "inprogress", "doing", "started": self = .inProgress
            case "dropped", "cancelled", "canceled": self = .dropped
            case "waiting": self = .waiting(who: "", until: nil)
            default: self = .open
            }
        case .object?:
            if let who = j?["waiting"]?.string ?? j?["waitingOn"]?.string {
                self = .waiting(who: who, until: j?["until"]?.string)
            } else if let by = j?["blocked"]?.string ?? j?["blockedBy"]?.string {
                self = .blocked(by: by)
            } else {
                self = .open
            }
        default: self = .open
        }
    }

    /// The JSON written for it (nil = remove the key: open).
    public var json: OrderedJSON? {
        switch self {
        case .open: return nil
        case .inProgress: return .string("in-progress")
        case .dropped: return .string("dropped")
        case let .waiting(who, until):
            var pairs: [(String, OrderedJSON)] = [("waiting", .string(who))]
            if let until { pairs.append(("until", .string(until))) }
            return .object(pairs)
        case let .blocked(by): return .object([("blocked", .string(by))])
        }
    }

    public var label: String? {
        switch self {
        case .open: return nil
        case .inProgress: return "in progress"
        case .dropped: return "dropped"
        case let .waiting(who, until):
            return "waiting" + (who.isEmpty ? "" : " on \(who)") + (until.map { " until \($0.replacingOccurrences(of: "T", with: " "))" } ?? "")
        case let .blocked(by): return "blocked by \(by)"
        }
    }
}

/// Why an open item isn't up next.
public enum Hold: Hashable, Sendable {
    case waiting(who: String, until: String?)
    /// The titles of what it waits on.
    case blocked(by: [String])

    public var label: String {
        switch self {
        case let .waiting(who, until):
            return "waiting" + (who.isEmpty ? "" : " on \(who)") + (until.map { " until \($0.replacingOccurrences(of: "T", with: " "))" } ?? "")
        case let .blocked(by): return "waits on " + by.map { "\"\($0)\"" }.joined(separator: ", ")
        }
    }
}

public struct TracksFile: Sendable {
    public var root: OrderedJSON
    public var format: OrderedJSON.Format
    public var tracks: [Track]
    public var updated: String?
    public var version: Int

    public init(text: String) throws {
        root = try OrderedJSON.parse(text)
        guard root["tracks"]?.array != nil else {
            throw OrderedJSON.ParseError(message: "it has no \"tracks\" list", offset: 0)
        }
        format = .detect(text)
        tracks = Tracks.decode(root)
        updated = root["updated"]?.string
        version = max(root["version"]?.int ?? 1, tracks.contains { $0.version == 2 } ? 2 : 1)
    }

    public var text: String { root.serialized(format) }
}

public enum Tracks {
    public enum EditError: Error, Equatable, Sendable {
        case notFound(String)
        /// Goals with parts follow their parts.
        case hasParts
    }

    // MARK: Reading

    static func decode(_ root: OrderedJSON) -> [Track] {
        (root["tracks"]?.array ?? []).enumerated().compactMap { n, t in
            guard case .object = t else { return nil }
            let id = t["id"]?.string ?? "track-\(n)"
            let project = t["project"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            if t["children"]?.array != nil {
                // Version 2: the track is a goal node.
                let node = decodeNode(t, fallbackId: id)
                var track = Track(name: t["name"]?.string ?? node.title, group: t["group"]?.string ?? "active", project: project,
                                  vision: t["vision"]?.string ?? "", goalDate: t["goalDate"]?.string,
                                  standing: t["standing"]?.string ?? "", version: 2, root: node)
                track.revisit = t["revisit"]?.string
                track.folder = t["folder"]?.string.flatMap(TrackFolders.clean)
                switch t["canvasCourse"] ?? t["canvasCourses"] {
                case .array(let a)?: track.canvasCourses = a.compactMap(\.int)
                case let v?: track.canvasCourses = v.int.map { [$0] } ?? []
                default: break
                }
                return track
            }
            // Version 1: milestones (weighted, needing all their tasks) under a track that needs all of them.
            let name = t["name"]?.string ?? id
            let milestones = (t["milestones"]?.array ?? []).enumerated().compactMap { mn, m -> TrackNode? in
                guard case .object = m else { return nil }
                let mid = m["id"]?.string ?? "milestone-\(mn)"
                let tasks = (m["tasks"]?.array ?? []).enumerated().compactMap { tn, x -> TrackNode? in
                    guard case .object = x else { return nil }
                    var task = decodeNode(x, fallbackId: "task-\(tn)")
                    task.kind = .task
                    return task
                }
                return TrackNode(id: mid, kind: .goal, title: m["title"]?.string ?? mid, due: m["due"]?.string,
                                 weight: number(m["weight"]) ?? 1, done: m["done"]?.bool ?? false, children: tasks)
            }
            return Track(name: name, group: t["group"]?.string ?? "active", project: project, vision: t["goal"]?.string ?? "",
                         goalDate: t["goalDate"]?.string, standing: t["standing"]?.string ?? "", version: 1,
                         root: TrackNode(id: id, kind: .goal, title: name, children: milestones))
        }
    }

    private static func number(_ v: OrderedJSON?) -> Double? {
        if case let .number(n)? = v { return Double(n) }
        return nil
    }

    private static func decodeNode(_ j: OrderedJSON, fallbackId: String) -> TrackNode {
        let id = j["id"]?.string ?? fallbackId
        let kids = j["children"]?.array ?? []
        let kind: TrackNode.Kind = j["kind"]?.string == "task" ? .task
            : j["kind"]?.string == "goal" || !kids.isEmpty ? .goal : .task
        var node = TrackNode(id: id, kind: kind, title: j["title"]?.string ?? id, rule: GoalRule(j["rule"]),
                         why: j["why"]?.string, due: j["due"]?.string, weight: number(j["weight"]) ?? 1,
                         done: j["done"]?.bool ?? false, owner: j["owner"]?.string ?? "me",
                         prompt: j["prompt"]?.string.flatMap { $0.isEmpty ? nil : $0 },
                         threadId: j["threadId"]?.string.flatMap(UUID.init),
                         children: kind == .task ? [] : kids.enumerated().compactMap { cn, c in
                             guard case .object = c else { return nil }
                             return decodeNode(c, fallbackId: "\(id)-\(cn)")
                         })
        node.status = NodeStatus(j["status"])
        switch j["after"] {
        case .string(let s)?: node.after = [s]
        case .array(let a)?: node.after = a.compactMap(\.string)
        default: break
        }
        node.evidence = j["evidence"].flatMap(EvidenceRule.init)
        node.doneBy = j["doneBy"]?.string
        node.estimate = j["estimate"]?.int.flatMap { $0 > 0 ? $0 : nil }
        node.workType = j["workType"]?.string
        node.plannedEvent = j["plannedEvent"].flatMap(PlannedEvent.init)
        node.remind = j["remind"]?.bool ?? false
        node.draft = j["draft"].flatMap(EmailDraft.init)
        node.proof = j["proof"]?.string
        node.outcome = j["outcome"]?.bool
        node.folder = j["folder"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        return node
    }

    // MARK: Progress

    /// A task: 1 if done. A goal: 1 if marked done; else by its rule: `all` = weighted mean of its parts,
    /// `any` = its best part, `atLeast N` = the N best parts' sum / N (capped at 1). 0 for a goal with no parts.
    /// Dropped parts don't count; an open task with partial evidence (37 of 100) counts that fraction.
    /// An outcome goal (won, accepted, paid…, or one with an evidence rule) that nothing but Claude's prep has moved
    /// counts at most `preparedCap`: prep alone never wins a fellowship (see `isPrepared`).
    public static func progress(_ n: TrackNode) -> Double {
        let p = ruleProgress(n)
        if !n.done, !n.isTask, p > preparedCap, isOutcome(n), !hasOwnProgress(n) { return preparedCap }
        return p
    }

    /// The most an outcome goal counts while only Claude-owned (claude/draft) tasks under it are done.
    public static let preparedCap = 0.5

    /// Words in a goal title that make it an outcome the world has to close (whole words, any case).
    public static let outcomeWords: Set<String> = ["won", "win", "wins", "accepted", "admitted", "raised", "paid",
                                                   "hired", "launched", "funded", "published", "merged", "offer",
                                                   "offers", "granted", "awarded", "signed", "selected"]

    /// A goal only the world closes: `outcome: true`, or (unless `outcome: false`) an evidence rule or an outcome
    /// word in its title.
    public static func isOutcome(_ n: TrackNode) -> Bool {
        guard !n.isTask else { return false }
        if let o = n.outcome { return o }
        if n.evidence != nil { return true }
        return hasOutcomeWord(n.title)
    }

    static func hasOutcomeWord(_ title: String) -> Bool {
        title.lowercased().split { !$0.isLetter }.contains { outcomeWords.contains(String($0)) }
    }

    /// Something other than Claude's prep moved this goal: one of your (`me`) tasks under it done or partly measured,
    /// a goal under it checked off by hand, or a node verified by evidence.
    public static func hasOwnProgress(_ n: TrackNode) -> Bool {
        n.children.contains { c in
            if c.isDropped { return false }
            if c.isTask {
                if c.isForClaude { return false }
                return c.done || (c.measured ?? 0) > 0
            }
            return c.done || hasOwnProgress(c)
        }
    }

    /// An outcome goal whose parts are all done or met, but only by Claude's prep: shown as "prepared", not met.
    public static func isPrepared(_ n: TrackNode) -> Bool {
        !n.done && !n.isTask && isOutcome(n) && !hasOwnProgress(n) && ruleProgress(n) >= 1 - 1e-9
    }

    /// The rule's own math, without the outcome cap on this node (parts below still have theirs).
    static func ruleProgress(_ n: TrackNode) -> Double {
        if n.done { return 1 }
        if n.isTask { return min(1, max(0, n.measured ?? 0)) }
        // A lost outcome stays in an `all` goal's math as 0: dropping it must not finish the goal.
        let live = n.children.filter { !$0.isDropped || (n.rule == .all && $0.isOutcomePart) }
        guard !live.isEmpty else { return min(1, max(0, n.measured ?? 0)) }
        let parts = live.map { $0.isDropped ? 0 : progress($0) }
        switch n.rule {
        case .all:
            let weights = live.map { max(0, $0.weight) }
            let total = weights.reduce(0, +)
            guard total > 0 else { return parts.reduce(0, +) / Double(parts.count) }
            return zip(weights, parts).reduce(0) { $0 + $1.0 * $1.1 } / total
        case .any:
            return parts.max() ?? 0
        case .atLeast(let k):
            let k = max(1, k)
            return min(1, parts.sorted(by: >).prefix(k).reduce(0, +) / Double(k))
        }
    }

    public static func progress(_ t: Track) -> Double { progress(t.root) }

    /// Done: progress 1 (or marked done).
    public static func isComplete(_ n: TrackNode) -> Bool { n.done || (!n.isDropped && progress(n) >= 1 - 1e-9) }

    // MARK: Dates

    /// When something is due. "YYYY-MM-DD" means the end of that day (so it's due until midnight);
    /// "YYYY-MM-DDTHH:MM" is local time. Full ISO 8601 with a zone also works.
    public static func dueDate(_ s: String?, calendar: Calendar = .current) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let parts = s.split(separator: "T", maxSplits: 1).map(String.init)
        let ymd = parts[0].split(separator: "-").compactMap { Int($0) }
        guard ymd.count == 3 else { return nil }
        var c = DateComponents(year: ymd[0], month: ymd[1], day: ymd[2])
        if parts.count == 1 {
            guard let start = calendar.date(from: c) else { return nil }
            return calendar.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-1)
        }
        let time = parts[1]
        if time.contains("Z") || time.contains("+") || time.dropFirst(2).contains("-") {
            let f = ISO8601DateFormatter()
            if let d = f.date(from: s) { return d }
            f.formatOptions.insert(.withFractionalSeconds)
            return f.date(from: s)
        }
        let hms = time.split(separator: ":").compactMap { Int($0.prefix(2)) }
        guard hms.count >= 2 else { return nil }
        c.hour = hms[0]; c.minute = hms[1]; c.second = hms.count > 2 ? hms[2] : 0
        return calendar.date(from: c)
    }

    /// Only a time was given (not just a day).
    public static func hasTime(_ s: String?) -> Bool { s?.contains("T") ?? false }

    public static func isOverdue(due: String?, done: Bool, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !done, let d = dueDate(due, calendar: calendar) else { return false }
        return d < now
    }

    /// Due later today (not yet overdue).
    public static func isDueToday(due: String?, done: Bool, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !done, let d = dueDate(due, calendar: calendar) else { return false }
        return d >= now && calendar.isDate(d, inSameDayAs: now)
    }

    /// Whole days from today to the goal date (negative once it's passed).
    public static func daysLeft(_ t: Track, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let d = dueDate(t.goalDate, calendar: calendar) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day
    }

    // MARK: Lists

    /// Every open task (and goal without parts) that still matters, in file order. A finished goal's leftover
    /// parts don't: once an `any` goal has its one, its other branches drop out.
    /// - includeHeld: also list items that are blocked or waiting (each says why in `hold`).
    /// - all: every track, to resolve `after` / blocked-by addresses in other tracks (default: just this one).
    public static func openItems(_ t: Track, in all: [Track] = [], includeHeld: Bool = true, now: Date = Date(),
                                 calendar: Calendar = .current) -> [TrackItem] {
        var out: [TrackItem] = []
        let world = all.isEmpty ? [t] : all
        func walk(_ n: TrackNode, path: [String], parent: String?, inherited: Hold?) {
            guard !isComplete(n), !n.isDropped else { return }
            let hold = inherited ?? Tracks.hold(n, trackId: t.id, in: world, now: now, calendar: calendar)
            if n.isCheckable {
                if !path.isEmpty, includeHeld || hold == nil {
                    var item = TrackItem(trackId: t.id, path: path, node: n, parentTitle: parent,
                                         due: dueDate(n.due, calendar: calendar))
                    item.hold = hold
                    out.append(item)
                }
                return
            }
            for c in n.children { walk(c, path: path + [c.id], parent: path.isEmpty ? nil : n.title, inherited: hold) }
        }
        walk(t.root, path: [], parent: nil, inherited: nil)
        return out
    }

    /// What to do next: open, unblocked items, in-progress first, then due soonest, then the rest in file order.
    public static func nextItems(_ t: Track, in all: [Track] = [], limit: Int = 3, now: Date = Date(),
                                 calendar: Calendar = .current) -> [TrackItem] {
        TrackLevel.next(t, under: [], in: all, limit: limit, now: now, calendar: calendar)
    }

    /// Open, unblocked items due today or already overdue, soonest first.
    public static func todayItems(_ t: Track, in all: [Track] = [], now: Date = Date(), calendar: Calendar = .current) -> [TrackItem] {
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return openItems(t, in: all, includeHeld: false, now: now, calendar: calendar)
            .filter { ($0.due ?? .distantFuture) < endOfToday }
            .sorted { $0.due! < $1.due! }
    }

    /// Open, unblocked Claude/draft tasks with a prompt and no thread yet, from goals that still need them.
    public static func startableItems(_ t: Track, in all: [Track] = [], now: Date = Date(),
                                      calendar: Calendar = .current) -> [TrackItem] {
        openItems(t, in: all, includeHeld: false, now: now, calendar: calendar)
            .filter { $0.node.isForClaude && $0.node.prompt != nil && $0.node.threadId == nil }
    }

    // MARK: Status and dependencies

    /// Resolve an `after` / blocked-by reference: a full address ("docs/pr-27-merged"), or a path inside this track
    /// when its first part isn't a track id.
    public static func resolve(_ ref: String, trackId: String, in all: [Track]) -> NodeAddress? {
        guard let a = NodeAddress(ref) else { return nil }
        if all.contains(where: { $0.id == a.track }) { return a }
        return NodeAddress(track: trackId, path: [a.track] + a.path)
    }

    /// Why a node can't be worked on right now (nil = it can): waiting on someone until a date, blocked by a node,
    /// or `after` nodes that aren't complete. References that don't resolve are ignored (the linter flags them).
    public static func hold(_ n: TrackNode, trackId: String, in all: [Track], now: Date = Date(),
                            calendar: Calendar = .current) -> Hold? {
        switch n.status {
        case let .waiting(who, until):
            if let until, let end = dueDate(until, calendar: calendar), end < now { break } // the wait is over
            return .waiting(who: who, until: until)
        case let .blocked(by):
            if let a = resolve(by, trackId: trackId, in: all), let b = all.node(at: a), !isComplete(b) {
                return .blocked(by: [b.title])
            }
        default: break
        }
        let open = n.after.compactMap { ref -> String? in
            guard let a = resolve(ref, trackId: trackId, in: all), let b = all.node(at: a) else { return nil }
            return isComplete(b) || b.isDropped ? nil : b.title
        }
        return open.isEmpty ? nil : .blocked(by: open)
    }

    /// Each node's hold in a track, by id path (for the tree view).
    public static func holds(_ t: Track, in all: [Track] = [], now: Date = Date(), calendar: Calendar = .current) -> [[String]: Hold] {
        var out: [[String]: Hold] = [:]
        let world = all.isEmpty ? [t] : all
        func walk(_ n: TrackNode, path: [String], inherited: Hold?) {
            let h = inherited ?? hold(n, trackId: t.id, in: world, now: now, calendar: calendar)
            if let h, !path.isEmpty { out[path] = h }
            for c in n.children { walk(c, path: path + [c.id], inherited: h) }
        }
        walk(t.root, path: [], inherited: nil)
        return out
    }

    // MARK: Editing (on the file's own JSON, so everything else in it stays as it was)

    /// Check or uncheck a task (or a goal with no parts). In a version 1 file its milestone's `done` follows its
    /// tasks; a version 2 goal's progress is computed, so nothing else is written.
    public static func setDone(_ done: Bool, track: String, path: [String], in root: inout OrderedJSON) throws {
        guard !path.isEmpty else { throw EditError.notFound("a task in \(track)") }
        try edit(track: track, path: path, in: &root) { n in
            if let kids = n["children"]?.array ?? n["tasks"]?.array, !kids.isEmpty { throw EditError.hasParts }
            n.set("done", .bool(done))
            if !done { n.remove("doneBy"); n.remove("proof") }
        }
        try edit(track: track, path: Array(path.dropLast()), in: &root) { parent in
            guard let tasks = parent["tasks"]?.array, !tasks.isEmpty else { return }
            let all = tasks.allSatisfy { $0["done"]?.bool == true }
            if parent["done"]?.bool != all { parent.set("done", .bool(all)) }
        }
    }

    /// Set (or, with nil, remove) keys on one node, in place. Nothing else in the file changes.
    public static func setFields(_ fields: [(String, OrderedJSON?)], track: String, path: [String],
                                 in root: inout OrderedJSON) throws {
        try edit(track: track, path: path, in: &root) { n in
            for (k, v) in fields { if let v { n.set(k, v) } else { n.remove(k) } }
        }
    }

    public static func setStatus(_ status: NodeStatus, track: String, path: [String], in root: inout OrderedJSON) throws {
        guard !path.isEmpty else { throw EditError.notFound("a node in \(track)") }
        try setFields([("status", status.json)], track: track, path: path, in: &root)
    }

    /// Check a node off because evidence showed it's done ("verified") or you confirmed inferred evidence
    /// ("confirmed"). Works on goals too (their `done` is the manual override).
    public static func setDoneWithProof(by: String, proof: String, track: String, path: [String],
                                        in root: inout OrderedJSON) throws {
        guard !path.isEmpty else { throw EditError.notFound("a node in \(track)") }
        try edit(track: track, path: path, in: &root) { n in
            n.set("done", .bool(true))
            n.set("doneBy", .string(by))
            n.set("proof", .string(proof))
        }
    }

    /// Add a node at the end of a goal's parts (v2 `children`, v1 `tasks`). Its id must be new among them.
    public static func addChild(_ child: OrderedJSON, track: String, path: [String], in root: inout OrderedJSON) throws {
        try edit(track: track, path: path, in: &root) { n in
            let key = n["children"] != nil ? "children" : n["tasks"] != nil ? "tasks" : "children"
            var kids = n[key]?.array ?? []
            if let id = child["id"]?.string, kids.contains(where: { $0["id"]?.string == id }) {
                throw EditError.notFound("a free id (\(id) is taken)")
            }
            kids.append(child)
            n.set(key, .array(kids))
        }
    }

    /// Remember the thread started for a task (nil forgets it).
    public static func setThread(_ threadId: UUID?, track: String, path: [String], in root: inout OrderedJSON) throws {
        guard !path.isEmpty else { throw EditError.notFound("a task in \(track)") }
        try edit(track: track, path: path, in: &root) { $0.set("threadId", threadId.map { .string($0.uuidString) } ?? .null) }
    }

    /// Change one node in place, found by its track and id path (v2 `children`, v1 `milestones` then `tasks`).
    private static func edit(track: String, path: [String], in root: inout OrderedJSON,
                             _ change: (inout OrderedJSON) throws -> Void) throws {
        guard var tracks = root["tracks"]?.array,
              let ti = tracks.firstIndex(where: { $0["id"]?.string == track }) else { throw EditError.notFound("track \(track)") }
        try descend(&tracks[ti], path: path[...], change)
        root.set("tracks", .array(tracks))
    }

    private static func descend(_ node: inout OrderedJSON, path: ArraySlice<String>,
                                _ change: (inout OrderedJSON) throws -> Void) throws {
        guard let id = path.first else { try change(&node); return }
        guard let key = ["children", "milestones", "tasks"].first(where: { node[$0]?.array != nil }),
              var kids = node[key]?.array,
              let i = kids.firstIndex(where: { $0["id"]?.string == id }) else { throw EditError.notFound(id) }
        try descend(&kids[i], path: path.dropFirst(), change)
        node.set(key, .array(kids))
    }

    // MARK: Threads and loops

    /// In every thread's system prompt (and, via `loopPrompt`, every loop run's) while the tracks file exists, so
    /// it stays current without the user asking. Kept short: it's in every prompt.
    /// - app: Automate's own binary, for `--track-pattern` / `--lint-track` (how to build or re-plan a whole track).
    /// - hasV1: some tracks still use the old milestones → tasks format.
    public static func threadPrompt(file: URL, version: Int = 2, app: String? = nil, hasV1: Bool = false) -> String {
        let shape = version >= 2
            ? "goal trees: a track is a goal node (`rule` all/any/{\"atLeast\":N}, `children`); leaves are `kind: " +
              "\"task\"` (id, title, owner, due, done, prompt). Find a node by its id path; never set a goal's `done` " +
              "(computed). New tasks go in the `children` of the goal they serve (short kebab-case `id`, `owner` " +
              "me/claude/draft; claude tasks get a `prompt`)" + (hasV1 ? "; older tracks may be milestones → tasks" : "")
            : "tracks → milestones → tasks with id, title, due, owner, done, prompt. New tasks go under the right " +
              "milestone (short kebab-case `id`, `owner` me/claude/draft; claude tasks get a `prompt`)"
        let notes = file.deletingLastPathComponent().appendingPathComponent("notes").path
        return """
        The user's goals live in \(file.path) (\(shape)). Keep it current without being asked: when your work \
        finishes a listed task, or the user says they did one, set its `done: true`; when you learn a new due date, \
        next step or standing, update that field or add a task. Edit only the keys that change, in place; never \
        reword, reorder or delete other entries or add/remove whole tracks unless asked; set the top-level `updated` \
        to now. Don't discuss it; if you changed it, end with one line like "Tracks: checked off 'Submit A6'". \
        Nodes are addressed <track>/<id>/<id>; each has an append-only notes log at \(notes)/<track>/<id path>.md \
        (`## YYYY-MM-DD HH:MM · <kind> · <source>`): after work on a node, append a short handoff (Done / Files / \
        Next / Open questions) or fact/decision. Externally checkable tasks get an `evidence` rule; `after` and \
        `status` mark order, waiting and dropped; `me` tasks over 30 min get `estimate` (minutes) and `workType`. \
        Priorities he states: dated line in priorities.md.
        """ + (app.map { app in
            let staging = file.deletingLastPathComponent().appendingPathComponent("staging").path
            return " To create or re-plan a whole track, don't edit the file: follow `\(app) --track-pattern`, write " +
                "\(staging)/<id>.json, run `\(app) --lint-track <file>` until it has no errors, and tell the user to " +
                "accept it on the Tracks page. One-field edits: `\(app) --track-set <address> <key> '<json>'`."
        } ?? "")
    }


    /// The same for a loop run, which may do it on its own (it doesn't need approval), and which shouldn't report
    /// anything just because it updated tracks.
    public static func loopPrompt(file: URL, version: Int = 2, app: String? = nil, hasV1: Bool = false) -> String {
        threadPrompt(file: file, version: version, app: app, hasV1: hasV1) + """
        \nKeeping that file current counts as safe to do automatically. A tracks update alone is not news: if \
        nothing else is worth reporting, still reply with only \(LoopMarkers.nothingToDo).
        """
    }

    /// Added to the first message of a thread started from a task on the Tracks page, so it checks off that task.
    public static func taskReference(track: Track, path: [String]) -> String {
        let ids = ([track.id] + path).map { "`\($0)`" }.joined(separator: " › ")
        return "(Tracks: this is task `\(path.last ?? "")` in track \(track.name), id path \(ids). "
            + "Set that task's `done: true` when it's finished.)"
    }

    // MARK: Morning text

    /// The morning text goes out at most once a day, from its time until 3 PM (later, e.g. after the Mac slept all
    /// morning, it's skipped for the day).
    public static let morningCutoffHour = 15

    /// Whether the morning text should go out now. `minute` = minutes after midnight (9:45 = 585).
    public static func morningIsDue(now: Date, minute: Int, lastSent: Date?, calendar: Calendar = .current) -> Bool {
        let today = calendar.startOfDay(for: now)
        if let lastSent, lastSent >= today { return false }
        guard let at = calendar.date(byAdding: .minute, value: minute, to: today),
              let cutoff = calendar.date(bySettingHour: morningCutoffHour, minute: 0, second: 0, of: now) else { return false }
        return now >= at && now < cutoff
    }

    /// A short text: what's overdue, what's due today, and what Claude could start (only from goals that still
    /// need them). nil when all three are empty. Parked tracks are left out.
    /// - stale: titles of threads idle 3+ days on a task that's still open.
    /// - looksDone: "title (track): proof" lines evidence suggests are done (numbered for you to confirm).
    public static func morningText(_ tracks: [Track], now: Date = Date(), calendar: Calendar = .current,
                                   stale: [String] = [], looksDone: [String] = [], capacity: [String] = []) -> String? {
        morning(tracks, now: now, calendar: calendar, stale: stale,
                looksDone: looksDone.map { TextLine(text: $0, address: "") }, capacity: capacity)?.text
    }

    /// The morning text with every actionable line numbered (overdue, due today, Looks done?), and what each number
    /// is, so a reply like "done 2" or "y 5" finds it.
    public static func morning(_ tracks: [Track], now: Date = Date(), calendar: Calendar = .current, stale: [String] = [],
                               looksDone: [TextLine] = [], capacity: [String] = []) -> (text: String, items: [NumberedItem])? {
        let live = tracks.filter { $0.group != "parked" }
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let asked = Set(looksDone.map(\.address).filter { !$0.isEmpty })
        var overdue: [(TrackItem, Track)] = []
        var today: [(TrackItem, Track)] = []
        for t in live {
            for item in openItems(t, in: tracks, includeHeld: false, now: now, calendar: calendar) where !asked.contains(item.id) {
                guard let due = item.due else { continue }
                if due < now { overdue.append((item, t)) } else if due < endOfToday { today.append((item, t)) }
            }
        }
        overdue.sort { $0.0.due! < $1.0.due! }
        today.sort { $0.0.due! < $1.0.due! }
        let startable = live.flatMap { t in startableItems(t, in: tracks, now: now, calendar: calendar) }
        guard !overdue.isEmpty || !today.isEmpty || !startable.isEmpty || !stale.isEmpty || !looksDone.isEmpty
                || !capacity.isEmpty else { return nil }

        func more(_ n: Int, shown: Int) -> String { n > shown ? " (+\(n - shown) more)" : "" }
        var items: [NumberedItem] = []
        func number(_ title: String, _ address: String, looksDone: UUID? = nil) -> String {
            items.append(NumberedItem(n: items.count + 1, address: address, title: title, looksDoneId: looksDone))
            return "\(items.count). "
        }
        var lines = ["Tracks · " + now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())]
        if !overdue.isEmpty {
            lines.append("⚠️ \(overdue.count) overdue:")
            lines += overdue.prefix(3).map { number($0.0.title, $0.0.id) + "\($0.0.title) (\($0.1.name))" }
            if overdue.count > 3 { lines[lines.count - 1] += more(overdue.count, shown: 3) }
        }
        if !today.isEmpty {
            lines.append("📅 Due today:")
            lines += today.prefix(3).map { item, t in
                let time = hasTime(item.dueText) ? item.due!.formatted(date: .omitted, time: .shortened) + " " : ""
                return number(item.title, item.id) + "\(time)\(item.title) (\(t.name))"
            }
            if today.count > 3 { lines[lines.count - 1] += more(today.count, shown: 3) }
        }
        if !startable.isEmpty {
            lines.append("✨ Claude can start: " + startable.prefix(3).map(\.title).joined(separator: "; ")
                         + more(startable.count, shown: 3))
            lines.append("One click each on the Tracks page.")
        }
        for c in capacity.prefix(2) { lines.append("⏳ Doesn't fit: " + c) }
        if !looksDone.isEmpty {
            lines.append("✅ Looks done?")
            lines += looksDone.prefix(3).map { number($0.text, $0.address, looksDone: $0.looksDoneId) + $0.text }
            if looksDone.count > 3 { lines[lines.count - 1] += more(looksDone.count, shown: 3) }
        }
        if !stale.isEmpty {
            lines.append("💤 Idle 3+ days: " + stale.prefix(2).joined(separator: "; ") + more(stale.count, shown: 2))
        }
        if !items.isEmpty { lines.append(TextCommands.footer(items)) }
        return (lines.joined(separator: "\n"), items)
    }

    /// The evening check-in: what's still open from today's planned blocks and today's dues, numbered. nil when
    /// nothing was planned or due today.
    /// - skipBlocks: planned-block event ids crossed off or skipped on Today (left out).
    public static func evening(_ tracks: [Track], now: Date = Date(), calendar: Calendar = .current,
                               skipBlocks: Set<String> = []) -> (text: String, items: [NumberedItem])? {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        var blocks: [(TrackItem, Track, Date)] = []
        var dues: [(TrackItem, Track)] = []
        for t in tracks where t.group != "parked" {
            for item in openItems(t, in: tracks, includeHeld: true, now: now, calendar: calendar) {
                if let p = item.node.plannedEvent, p.start >= start, p.start < end {
                    if !skipBlocks.contains(p.id) { blocks.append((item, t, p.start)) }
                }
                else if let d = item.due, d >= start, d < end { dues.append((item, t)) }
            }
        }
        guard !blocks.isEmpty || !dues.isEmpty else { return nil }
        blocks.sort { $0.2 < $1.2 }
        dues.sort { $0.0.due! < $1.0.due! }
        var items: [NumberedItem] = []
        var lines = ["Evening check-in · " + now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                     "What did you finish today? Reply in your own words (or \"done 1 3\")."]
        if !blocks.isEmpty {
            lines.append("Today's blocks, still open:")
            for (item, t, at) in blocks.prefix(6) {
                items.append(NumberedItem(n: items.count + 1, address: item.id, title: item.title, looksDoneId: nil))
                lines.append("\(items.count). \(at.formatted(date: .omitted, time: .shortened)) \(item.title) (\(t.name))")
            }
        }
        if !dues.isEmpty {
            lines.append("Due today, still open:")
            for (item, t) in dues.prefix(6) {
                items.append(NumberedItem(n: items.count + 1, address: item.id, title: item.title, looksDoneId: nil))
                lines.append("\(items.count). \(item.title) (\(t.name))")
            }
        }
        return (lines.joined(separator: "\n"), items)
    }

}

extension Tracks {
    /// Read the file as it is on disk now.
    public static func load(_ url: URL) throws -> TracksFile {
        try TracksFile(text: String(contentsOf: url, encoding: .utf8))
    }

    /// Change the file on disk: read it fresh (so edits other threads made since are kept), apply `change` to it,
    /// and write it back atomically. Nothing is written if the change leaves it as it was.
    @discardableResult
    public static func update(_ url: URL, _ change: (inout OrderedJSON) throws -> Void) throws -> TracksFile {
        var file = try load(url)
        let before = file.root
        try change(&file.root)
        guard file.root != before else { return file }
        try Data(file.text.utf8).write(to: url, options: .atomic)
        return try load(url)
    }
}
