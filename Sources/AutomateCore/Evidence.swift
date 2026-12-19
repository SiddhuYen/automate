import Foundation
#if canImport(Darwin)
import Darwin
#endif

// Tracks verify themselves (BRAINSTORM-tracks-as-center.md §4): a task (or goal) can carry an `evidence` rule that
// Automate checks on its own, read-only. Deterministic checks (canvas, git, file, url) run on the app's tick without
// Claude; email/sent/calendar need the Gmail and Calendar tools, so they're batched into one cheap Claude run.

/// How Automate can tell a node is done. In the file:
///   {"type": "canvas", "course": 1234, "assignment": 5678}          (or "assignment": [ids], or "name": "Worksheet #3")
///   {"type": "email", "query": "from:greenhouse subject:\"Thank you for applying\" Hooli"}
///   {"type": "sent", "to": "jon@x.com", "subject": "pilot"}
///   {"type": "git", "repo": "~/code/garden", "tag": "v0.9.2"}             (or "branch": "x", "into": "main")
///   {"type": "git", "github": "owner/repo", "pr": 27}                    (merged, via gh)
///   {"type": "file", "glob": "~/code/x/data/*/*.npz", "min": 40}
///   {"type": "url", "url": "https://…", "json": "a.b.0.c" | "regex": "(\\d+) installs", "target": 100}
///   {"type": "calendar", "title": "Initech call"}                         (asks you to confirm: Looks done?)
/// Optional on any: "label" (what the number means, e.g. "installs").
public struct EvidenceRule: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case canvas(course: Int, assignments: [Int], name: String?)
        case email(query: String)
        case sent(to: String?, subject: String?)
        case gitTag(repo: String, tag: String)
        case gitMerged(repo: String, branch: String, into: String)
        case pullRequest(github: String, number: Int)
        case file(glob: String, min: Int)
        case url(url: String, json: String?, regex: String?)
        case calendar(title: String)
    }

    public var kind: Kind
    /// For url (done once the number reaches it); file uses `min`.
    public var target: Double?
    public var label: String?

    public init(kind: Kind, target: Double? = nil, label: String? = nil) {
        self.kind = kind; self.target = target; self.label = label
    }

    public init?(_ j: OrderedJSON) {
        guard case .object = j, let type = j["type"]?.string?.lowercased() else { return nil }
        func int(_ k: String) -> Int? { j[k]?.int ?? j[k]?.string.flatMap { Int($0) } }
        let label = j["label"]?.string
        let target = j["target"]?.double ?? j["target"]?.string.flatMap { Double($0) }
        switch type {
        case "canvas":
            guard let course = int("course") else { return nil }
            var ids: [Int] = []
            switch j["assignment"] ?? j["assignments"] {
            case .number(let n)?: if let i = Int(n) { ids = [i] }
            case .string(let s)?: if let i = Int(s) { ids = [i] }
            case .array(let a)?: ids = a.compactMap { $0.int ?? $0.string.flatMap { Int($0) } }
            default: break
            }
            let name = j["name"]?.string ?? (j["assignment"]?.string.flatMap { Int($0) == nil ? $0 : nil })
            guard !ids.isEmpty || name != nil else { return nil }
            self.init(kind: .canvas(course: course, assignments: ids, name: name), label: label)
        case "email":
            guard let q = j["query"]?.string, !q.isEmpty else { return nil }
            self.init(kind: .email(query: q), label: label)
        case "sent":
            let to = j["to"]?.string, subject = j["subject"]?.string
            guard to != nil || subject != nil else { return nil }
            self.init(kind: .sent(to: to, subject: subject), label: label)
        case "git", "github":
            if let pr = int("pr"), let gh = j["github"]?.string ?? j["repo"]?.string.flatMap({ $0.contains("/") && !$0.hasPrefix("~") && !$0.hasPrefix("/") ? $0 : nil }) {
                self.init(kind: .pullRequest(github: gh, number: pr), label: label)
            } else if let repo = j["repo"]?.string, let tag = j["tag"]?.string {
                self.init(kind: .gitTag(repo: repo, tag: tag), label: label)
            } else if let repo = j["repo"]?.string, let branch = j["branch"]?.string {
                self.init(kind: .gitMerged(repo: repo, branch: branch, into: j["into"]?.string ?? "main"), label: label)
            } else {
                return nil
            }
        case "file", "files":
            guard let glob = j["glob"]?.string ?? j["path"]?.string else { return nil }
            self.init(kind: .file(glob: glob, min: int("min") ?? Int(target ?? 1)), label: label)
        case "url":
            guard let url = j["url"]?.string, j["json"]?.string != nil || j["regex"]?.string != nil else { return nil }
            self.init(kind: .url(url: url, json: j["json"]?.string, regex: j["regex"]?.string), target: target, label: label)
        case "calendar":
            guard let t = j["title"]?.string, !t.isEmpty else { return nil }
            self.init(kind: .calendar(title: t), label: label)
        default:
            return nil
        }
    }

    /// Needs the Gmail / Calendar tools (one batched Claude run), not a local check.
    public var needsClaude: Bool {
        switch kind {
        case .email, .sent, .calendar: return true
        default: return false
        }
    }

    /// Only ever suggests (Looks done?), never checks off on its own.
    public var isInferred: Bool { if case .calendar = kind { return true }; return false }

    /// Seconds between checks: local ones often, network ones every 45 min.
    public var interval: TimeInterval {
        switch kind {
        case .file, .gitTag, .gitMerged: return 10 * 60
        case .canvas, .pullRequest, .url: return 45 * 60
        case .email, .sent, .calendar: return 4 * 3600
        }
    }

    /// "Canvas 1234 #5678", "file count ≥ 40", … for tooltips.
    public var summary: String {
        switch kind {
        case let .canvas(course, ids, name):
            return "Canvas course \(course): " + (ids.isEmpty ? "\"\(name ?? "")\"" : ids.map { "#\($0)" }.joined(separator: ", ")) + " submitted"
        case let .email(q): return "an email matching \(q)"
        case let .sent(to, subject): return "a sent email" + (to.map { " to \($0)" } ?? "") + (subject.map { " about \"\($0)\"" } ?? "")
        case let .gitTag(repo, tag): return "tag \(tag) in \(repo)"
        case let .gitMerged(repo, branch, into): return "\(branch) merged into \(into) in \(repo)"
        case let .pullRequest(gh, n): return "\(gh) PR #\(n) merged"
        case let .file(glob, min): return "≥ \(min) files matching \(glob)"
        case let .url(url, _, _): return (label ?? "a number") + " from \(url)" + (target.map { " reaching \(Evidence.number($0))" } ?? "")
        case let .calendar(title): return "a \"\(title)\" event that happened"
        }
    }

    public var icon: String {
        switch kind {
        case .canvas: return "graduationcap"
        case .email, .sent: return "envelope"
        case .gitTag, .gitMerged, .pullRequest: return "arrow.triangle.branch"
        case .file: return "doc.on.doc"
        case .url: return "chart.line.uptrend.xyaxis"
        case .calendar: return "calendar"
        }
    }
}

public enum EvidenceOutcome: Equatable, Sendable {
    /// Deterministic proof it's done.
    case done(proof: String)
    /// Probably done; ask (Looks done?).
    case looksDone(proof: String)
    /// A reading (37 of 100); `target` nil = just a number to show.
    case progress(value: Double, target: Double?, proof: String)
    case notYet(note: String)
    case failed(String)
}

/// The outside world, swappable in tests.
public struct EvidenceIO: Sendable {
    /// Run a program: (exit status, stdout).
    public var run: @Sendable (_ exe: String, _ args: [String]) -> (Int32, String)
    /// GET a URL: (HTTP status, body), nil when it couldn't connect.
    public var fetch: @Sendable (_ url: URL) -> (Int, Data)?
    public var glob: @Sendable (_ pattern: String) -> [String]
    /// A read-only Canvas helper script (`canvas.sh /api/v1/...` prints JSON); nil = no Canvas.
    public var canvasHelper: String?
    /// The `gh` command, if installed.
    public var gh: String?
    /// Canvas set up in Settings → Connections: a read-only GET of an /api/v1/… path with canvas.sh's exit codes.
    /// Used before `canvasHelper` when set.
    public var canvasGet: (@Sendable (_ path: String) -> (Int32, String))?

    public init(run: @escaping @Sendable (String, [String]) -> (Int32, String),
                fetch: @escaping @Sendable (URL) -> (Int, Data)?,
                glob: @escaping @Sendable (String) -> [String], canvasHelper: String?, gh: String?,
                canvasGet: (@Sendable (String) -> (Int32, String))? = nil) {
        self.run = run; self.fetch = fetch; self.glob = glob; self.canvasHelper = canvasHelper; self.gh = gh
        self.canvasGet = canvasGet
    }

    /// `canvasSite`: the school's Canvas from Settings → Connections (token read from its file at each call).
    public static func live(canvasHelper: String?, canvasSite: String? = nil) -> EvidenceIO {
        let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
        let get: (@Sendable (String) -> (Int32, String))? = canvasSite.map { site in
            { path in CanvasConnection.get(site: site, path: path, token: CanvasConnection.readToken()) }
        }
        return EvidenceIO(run: Evidence.runProcess, fetch: Evidence.httpGet, glob: Evidence.expandGlob,
                          canvasHelper: canvasHelper, gh: gh, canvasGet: get)
    }
}

/// One Canvas assignment and your submission.
public struct CanvasAssignment: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var dueAt: Date?
    public var state: String?
    public var submittedAt: Date?
    public var score: Double?
    public var types: [String]

    /// Handed in: submitted online, or graded above 0 (paper work graded in class). A 0 with no submission is a
    /// missing assignment, not done.
    public var isDone: Bool {
        submittedAt != nil || state == "submitted" || state == "pending_review" || (state == "graded" && (score ?? 0) > 0)
    }

    public var proof: String {
        if let d = submittedAt { return "Canvas: \"\(name)\" submitted \(Evidence.shortDate(d))" }
        if state == "graded", let s = score { return "Canvas: \"\(name)\" graded \(Evidence.number(s))" }
        return "Canvas: \"\(name)\" \(state ?? "submitted")"
    }
}

public enum Evidence {
    // MARK: Checking

    /// Check one rule. `canvas` caches each course's assignments for this round (one GET per course).
    public static func check(_ rule: EvidenceRule, io: EvidenceIO, canvas: inout [Int: Result<[CanvasAssignment], CanvasError>],
                             now: Date = Date()) -> EvidenceOutcome {
        switch rule.kind {
        case let .canvas(course, ids, name):
            if canvas[course] == nil { canvas[course] = canvasAssignments(course: course, io: io) }
            switch canvas[course]! {
            case .failure(let e): return .failed(e.message)
            case .success(let all):
                var wanted = ids.compactMap { id in all.first { $0.id == id } }
                if let name, ids.isEmpty {
                    let n = normalized(name)
                    wanted = all.filter { normalized($0.name) == n }
                    if wanted.isEmpty { wanted = all.filter { normalized($0.name).contains(n) } }
                }
                guard !wanted.isEmpty else { return .failed("no such assignment in Canvas course \(course)") }
                let done = wanted.filter(\.isDone)
                if done.count == wanted.count { return .done(proof: done.map(\.proof).joined(separator: "; ")) }
                if wanted.count > 1 {
                    return .progress(value: Double(done.count), target: Double(wanted.count),
                                     proof: "Canvas: \(done.count) of \(wanted.count) submitted")
                }
                let a = wanted[0]
                return .notYet(note: a.state == "graded" ? "Canvas: graded \(number(a.score ?? 0)) with no submission (missing)"
                               : "Canvas: not submitted yet")
            }

        case let .gitTag(repo, tag):
            let (status, out) = io.run("/usr/bin/git", ["-C", expand(repo), "tag", "-l", tag])
            guard status == 0 else { return .failed("git couldn't read \(repo)") }
            return out.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == tag }
                ? .done(proof: "git: tag \(tag) exists in \((repo as NSString).lastPathComponent)") : .notYet(note: "no tag \(tag) yet")

        case let .gitMerged(repo, branch, into):
            let (status, _) = io.run("/usr/bin/git", ["-C", expand(repo), "merge-base", "--is-ancestor", branch, into])
            switch status {
            case 0: return .done(proof: "git: \(branch) is merged into \(into)")
            case 1: return .notYet(note: "\(branch) isn't merged into \(into) yet")
            default: return .failed("git couldn't compare \(branch) and \(into) in \(repo)")
            }

        case let .pullRequest(gh, number):
            if let ghExe = io.gh {
                let (status, out) = io.run(ghExe, ["pr", "view", String(number), "-R", gh, "--json", "state,mergedAt"])
                if status == 0, let d = out.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    return prOutcome(merged: o["mergedAt"] as? String, state: o["state"] as? String, gh: gh, number: number)
                }
            }
            // Public repos without gh.
            guard let url = URL(string: "https://api.github.com/repos/\(gh)/pulls/\(number)"), let (code, data) = io.fetch(url) else {
                return .failed("couldn't reach GitHub for \(gh)#\(number)")
            }
            guard code == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failed("GitHub answered \(code) for \(gh)#\(number)")
            }
            return prOutcome(merged: o["merged_at"] as? String, state: (o["state"] as? String)?.uppercased(), gh: gh, number: number)

        case let .file(pattern, min):
            let count = io.glob(expand(pattern)).count
            let what = rule.label ?? "files"
            if count >= max(min, 1) { return .done(proof: "\(count) \(what) (needed \(min))") }
            return .progress(value: Double(count), target: Double(max(min, 1)), proof: "\(count) of \(min) \(what)")

        case let .url(urlString, json, regex):
            guard let url = URL(string: urlString), let (code, data) = io.fetch(url) else { return .failed("couldn't reach \(urlString)") }
            guard (200..<300).contains(code) else { return .failed("\(urlString) answered \(code)") }
            let value: Double?
            if let json { value = jsonNumber(data, path: json) }
            else { value = regex.flatMap { regexNumber(String(decoding: data, as: UTF8.self), pattern: $0) } }
            guard let value else { return .failed("no number found at \(json ?? regex ?? "") in \(urlString)") }
            let what = rule.label.map { " \($0)" } ?? ""
            if let t = rule.target, value >= t { return .done(proof: "\(number(value))\(what) (target \(number(t)))") }
            return .progress(value: value, target: rule.target,
                             proof: rule.target.map { "\(number(value)) of \(number($0))\(what)" } ?? "\(number(value))\(what)")

        case .email, .sent, .calendar:
            return .failed("checked in the daily email/calendar run")
        }
    }

    static func prOutcome(merged: String?, state: String?, gh: String, number: Int) -> EvidenceOutcome {
        if let merged, !merged.isEmpty {
            let date = ISO8601DateFormatter().date(from: merged).map { " " + shortDate($0) } ?? ""
            return .done(proof: "GitHub: \(gh)#\(number) merged\(date)")
        }
        if state == "CLOSED" { return .notYet(note: "\(gh)#\(number) was closed without merging") }
        return .notYet(note: "\(gh)#\(number) is still open")
    }

    public struct CanvasError: Error, Equatable, Sendable { public var message: String }

    public static func canvasAssignments(course: Int, io: EvidenceIO) -> Result<[CanvasAssignment], CanvasError> {
        let path = "/api/v1/courses/\(course)/assignments?per_page=100&include[]=submission"
        let status: Int32, out: String
        if let get = io.canvasGet {
            (status, out) = get(path)
        } else if let helper = io.canvasHelper {
            (status, out) = io.run(helper, [path])
        } else {
            return .failure(CanvasError(message: "Canvas isn't set up (Settings → Connections → Canvas, or a canvas.sh in one of your projects)"))
        }
        guard status == 0 else {
            return .failure(CanvasError(message: status == 3 || status == 2 ? "the Canvas token is missing or expired (Settings → Connections → Canvas)" : "Canvas didn't answer (exit \(status))"))
        }
        return parseCanvas(out).map { .success($0) } ?? .failure(CanvasError(message: "couldn't read Canvas's answer"))
    }

    public static func parseCanvas(_ json: String) -> [CanvasAssignment]? {
        guard let data = json.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        return arr.compactMap { a in
            guard let id = (a["id"] as? NSNumber)?.intValue, let name = a["name"] as? String else { return nil }
            let sub = a["submission"] as? [String: Any]
            return CanvasAssignment(id: id, name: name.trimmingCharacters(in: .whitespaces),
                                    dueAt: (a["due_at"] as? String).flatMap(iso.date(from:)),
                                    state: sub?["workflow_state"] as? String,
                                    submittedAt: (sub?["submitted_at"] as? String).flatMap(iso.date(from:)),
                                    score: (sub?["score"] as? NSNumber)?.doubleValue,
                                    types: a["submission_types"] as? [String] ?? [])
        }
    }

    /// Canvas assignments with a due date in the next 6 weeks (or the last day) that no task covers yet: proposed
    /// as new tasks (Looks new), never added on their own.
    public static func newAssignments(_ all: [CanvasAssignment], known ids: Set<Int>, knownTitles: [String],
                                      dismissed: Set<String>, course: Int, now: Date = Date()) -> [CanvasAssignment] {
        let titles = knownTitles.map(normalized)
        return all.filter { a in
            guard let due = a.dueAt, due > now.addingTimeInterval(-86400), due < now.addingTimeInterval(42 * 86400),
                  !a.isDone, !ids.contains(a.id), !dismissed.contains("canvas:\(course):\(a.id)") else { return false }
            let n = normalized(a.name)
            return !titles.contains { $0 == n || (n.count >= 6 && $0.contains(n)) || ($0.count >= 6 && n.contains($0)) }
        }
    }

    // MARK: Email / sent / calendar (one batched Claude run)

    public struct BatchCheck: Equatable, Sendable {
        public var id: String
        public var rule: EvidenceRule
        public var title: String
        public init(id: String, rule: EvidenceRule, title: String) { self.id = id; self.rule = rule; self.title = title }
    }

    public struct BatchResult: Equatable, Sendable {
        public var id: String
        public var matched: Bool
        public var proof: String
    }

    /// The tools the batch run may use: read-only Gmail and Calendar.
    public static let batchTools = [
        "mcp__claude_ai_Gmail__search_threads", "mcp__claude_ai_Gmail__get_thread", "mcp__claude_ai_Gmail__get_message",
        "mcp__claude_ai_Google_Calendar__list_events", "mcp__claude_ai_Google_Calendar__search_events",
        "mcp__claude_ai_Google_Calendar__list_calendars",
    ]

    public static func batchPrompt(_ checks: [BatchCheck], now: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        let lines = checks.map { c -> String in
            switch c.rule.kind {
            case let .email(q): return "{\"id\": \"\(c.id)\", \"check\": \"inbox\", \"gmail_query\": \(quote(q))}"
            case let .sent(to, subject):
                let q = "in:sent" + (to.map { " to:\($0)" } ?? "") + (subject.map { " subject:(\($0))" } ?? "")
                return "{\"id\": \"\(c.id)\", \"check\": \"sent\", \"gmail_query\": \(quote(q))}"
            case let .calendar(title):
                return "{\"id\": \"\(c.id)\", \"check\": \"calendar\", \"event_title\": \(quote(title))}"
            default: return ""
            }
        }.filter { !$0.isEmpty }
        return """
        Read-only evidence check for Automate. Now: \(f.string(from: now)). For each check below, use the Gmail or Google \
        Calendar tools (read only: never send, draft, label, delete or change anything):
        - "inbox"/"sent": run the gmail_query (newer_than:60d added if it has no date limit). matched = at least one result.
        - "calendar": look for an event whose title matches event_title in the last 30 days that has already ended and \
        that the user didn't decline. matched = such an event exists.
        proof = one short line (sender + subject + date, or event title + date). If a tool is missing, matched=false and \
        proof="no Gmail tools" / "no Calendar tools".

        Checks:
        \(lines.joined(separator: "\n"))

        Reply with ONLY a JSON array, one object per check: [{"id": "...", "matched": true, "proof": "..."}]
        """
    }

    /// The JSON array in the batch run's answer (tolerates text around it).
    public static func parseBatch(_ text: String) -> [BatchResult] {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let id = o["id"] as? String else { return nil }
            let matched = (o["matched"] as? Bool) ?? ((o["matched"] as? String)?.lowercased() == "true")
            return BatchResult(id: id, matched: matched, proof: (o["proof"] as? String) ?? "")
        }
    }

    // MARK: Readings applied to the tree

    /// Fill in partial progress (value / target) on open nodes, by address.
    public static func applyReadings(_ tracks: [Track], _ readings: [String: EvidenceState.Reading]) -> [Track] {
        guard !readings.isEmpty else { return tracks }
        func walk(_ n: inout TrackNode, _ a: NodeAddress) {
            if let r = readings[a.description], let t = r.target, t > 0, let v = r.value, !n.done {
                n.measured = min(1, max(0, v / t))
            }
            for i in n.children.indices { walk(&n.children[i], NodeAddress(track: a.track, path: a.path + [n.children[i].id])) }
        }
        return tracks.map { t in
            var t = t
            walk(&t.root, NodeAddress(track: t.id))
            return t
        }
    }

    /// Every open, not-dropped node with a rule, with its address.
    public static func rules(in tracks: [Track]) -> [(NodeAddress, TrackNode, EvidenceRule)] {
        var out: [(NodeAddress, TrackNode, EvidenceRule)] = []
        func walk(_ n: TrackNode, _ a: NodeAddress) {
            guard !n.isDropped else { return }
            if let r = n.evidence, !Tracks.isComplete(n) { out.append((a, n, r)) }
            for c in n.children { walk(c, NodeAddress(track: a.track, path: a.path + [c.id])) }
        }
        for t in tracks where t.group != "parked" { walk(t.root, NodeAddress(track: t.id)) }
        return out
    }

    // MARK: Helpers

    public static func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }

    static func normalized(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public static func number(_ v: Double) -> String {
        v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(format: "%.1f", v)
    }

    static func shortDate(_ d: Date) -> String {
        d.formatted(.dateTime.month(.abbreviated).day())
    }

    static func quote(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// A number at a dotted path ("data.last_week", "levels.0.solvers"); "*" sums over an array ("levels.*.solvers").
    public static func jsonNumber(_ data: Data, path: String) -> Double? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        func dig(_ v: Any, _ parts: ArraySlice<String>) -> Double? {
            guard let key = parts.first else {
                if let n = v as? NSNumber { return n.doubleValue }
                if let s = v as? String { return Double(s.replacingOccurrences(of: ",", with: "")) }
                return nil
            }
            let rest = parts.dropFirst()
            if key == "*", let arr = v as? [Any] {
                let vals = arr.compactMap { dig($0, rest) }
                return vals.isEmpty ? nil : vals.reduce(0, +)
            }
            if let arr = v as? [Any], let i = Int(key) { return i < arr.count ? dig(arr[i], rest) : nil }
            if let o = v as? [String: Any], let next = o[key] { return dig(next, rest) }
            return nil
        }
        return dig(root, path.split(separator: ".").map(String.init)[...])
    }

    /// The first capture group (or the whole match) of a regex, as a number.
    public static func regexNumber(_ text: String, pattern: String) -> Double? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let r = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
        guard let range = Range(r, in: text) else { return nil }
        return Double(text[range].replacingOccurrences(of: ",", with: ""))
    }

    @Sendable public static func runProcess(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        env["GH_PROMPT_DISABLED"] = "1"
        p.environment = env
        do { try p.run() } catch { return (127, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Sendable public static func httpGet(_ url: URL) -> (Int, Data)? {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Automate-evidence-check", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Int, Data)?
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse { result = (http.statusCode, data ?? Data()) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 25)
        return result
    }

    @Sendable public static func expandGlob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].flatMap { String(cString: $0) } }
    }
}

// MARK: - State (kept in <data>/evidence.json, not in tracks.json)

public struct EvidenceState: Codable, Equatable, Sendable {
    public struct Reading: Codable, Equatable, Sendable {
        public var value: Double?
        public var target: Double?
        public var note: String
        public var checkedAt: Date
        public var failed: Bool

        public init(value: Double?, target: Double?, note: String, checkedAt: Date, failed: Bool) {
            self.value = value; self.target = target; self.note = note; self.checkedAt = checkedAt; self.failed = failed
        }
    }

    /// "Looks done?": evidence that's inferred (or verified while auto-verify is off), waiting for one tap.
    public struct LooksDone: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var address: String
        public var title: String
        public var proof: String
        public var foundAt: Date
        /// Deterministic evidence that only waits because auto-verify is off (or you unchecked it once).
        public var verified: Bool
        /// A planned calendar block that ended while the task is open: "Did you do it?" (Done / Reschedule).
        public var block: Bool?
        /// A moment whose time passed while open: "Did it happen?" (Done / Missed → new date).
        public var moment: Bool?
    }

    /// A Canvas assignment no task covers yet, proposed as a new task under its class track.
    public struct LooksNew: Codable, Equatable, Identifiable, Sendable {
        public var id: String { "canvas:\(course):\(assignment)" }
        public var track: String
        /// The goal it would go under (id path).
        public var parent: [String]
        public var course: Int
        public var assignment: Int
        public var name: String
        public var due: Date?

        public init(track: String, parent: [String], course: Int, assignment: Int, name: String, due: Date?) {
            self.track = track; self.parent = parent; self.course = course; self.assignment = assignment
            self.name = name; self.due = due
        }
    }

    public var readings: [String: Reading] = [:]
    public var lastChecked: [String: Date] = [:]
    public var looksDone: [LooksDone] = []
    public var looksNew: [LooksNew] = []
    /// "address|proof" you said wasn't done, and "canvas:<course>:<id>" you dismissed: never asked again.
    public var rejected: [String] = []
    /// Addresses you unchecked after evidence checked them off: from then on they only ask (Looks done?).
    public var askOnly: [String] = []
    public var lastBatch: Date?
    public var lastCanvasScan: Date?

    public init() {}

    public func isRejected(_ address: String, proof: String) -> Bool { rejected.contains(address + "|" + proof) }

    /// Queue a Looks-done item once (not if it's queued already or you said no to this proof).
    public mutating func ask(address: String, title: String, proof: String, verified: Bool, now: Date = Date()) -> Bool {
        guard !isRejected(address, proof: proof), !looksDone.contains(where: { $0.address == address }) else { return false }
        looksDone.append(LooksDone(id: UUID(), address: address, title: title, proof: proof, foundAt: now, verified: verified))
        return true
    }
}
