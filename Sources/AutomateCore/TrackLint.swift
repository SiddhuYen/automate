import Foundation

/// Checks a version 2 track (one goal tree: see SCHEMA-v2.md and `TrackArchitect.pattern`) before it's accepted
/// into tracks.json. Errors block accepting it; warnings are things the pattern advises against.
public enum TrackLint {
    public struct Report: Equatable, Sendable {
        public var errors: [String] = []
        public var warnings: [String] = []
        /// The track as Automate reads it (nil if it couldn't be read at all).
        public var track: Track?
        public var taskCount = 0

        public var isClean: Bool { errors.isEmpty && warnings.isEmpty }
    }

    public static let groups = ["school", "active", "parked"]
    public static let owners = ["me", "claude", "draft"]
    public static let maxTitle = 60
    public static let maxPromptWords = 60
    public static let maxDepth = 5
    public static let maxTasks = 90

    /// Lint the text of a staged track file (one track object) or a whole tracks file ({"tracks": [...]}, one
    /// report per track).
    /// - creating: it's a new plan, so open tasks dated in the past are suspicious (off for tracks already in use).
    public static func lint(text: String, creating: Bool = true, now: Date = Date(),
                            calendar: Calendar = .current) -> [Report] {
        let json: OrderedJSON
        do {
            json = try OrderedJSON.parse(text)
        } catch let e as OrderedJSON.ParseError {
            return [Report(errors: ["Invalid JSON: \(e.message) (at byte \(e.offset))."])]
        } catch {
            return [Report(errors: ["Invalid JSON."])]
        }
        if let tracks = json["tracks"]?.array {
            if tracks.isEmpty { return [Report(errors: ["The \"tracks\" list is empty."])] }
            return tracks.map { lint(track: $0, creating: creating, now: now, calendar: calendar) }
        }
        return [lint(track: json, creating: creating, now: now, calendar: calendar)]
    }

    /// Lint one track object (the root goal node plus group, project, vision, goalDate, standing).
    public static func lint(track root: OrderedJSON, creating: Bool = true, now: Date = Date(),
                            calendar: Calendar = .current) -> Report {
        var r = Report()
        guard case .object = root else { return Report(errors: ["A track must be a JSON object."]) }
        let rootId = root["id"]?.string ?? "track"

        // The track's own fields.
        if root["kind"]?.string != "goal" { r.errors.append("\(rootId): the track must be a goal (\"kind\": \"goal\").") }
        for key in ["vision", "standing", "group"] where (root[key]?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            r.errors.append("\(rootId): missing \"\(key)\".")
        }
        if let g = root["group"]?.string, !g.isEmpty, !groups.contains(g) {
            r.errors.append("\(rootId): group \"\(g)\" isn't one of school, active, parked.")
        }
        switch root["project"] {
        case nil, .null?, .string?: break
        default: r.errors.append("\(rootId): \"project\" must be a project name or null.")
        }
        switch root["goalDate"] {
        case nil, .null?: break
        case .string(let s)? where s.count == 10 && Tracks.dueDate(s, calendar: calendar) != nil: break
        default: r.errors.append("\(rootId): goalDate must be \"YYYY-MM-DD\" or null.")
        }
        let kids = root["children"]?.array ?? []
        if kids.count == 1 || kids.count > 6 {
            r.warnings.append("\(rootId): \(kids.count) top-level parts (the pattern uses 2–6 pillars).")
        }

        var seen: [String: Int] = [:]
        var estimateMissing = 0
        /// (where, reference) for `after` and blocked-by, checked once every id is known.
        var refs: [(String, String)] = []
        var paths: Set<String> = []
        var tasks = 0
        var deepest = 0
        func walk(_ n: OrderedJSON, path: [String], depth: Int) {
            guard case .object = n else {
                r.errors.append("\(path.joined(separator: " › ")): every part must be a JSON object.")
                return
            }
            let id = n["id"]?.string ?? ""
            let here = (path + [id.isEmpty ? "?" : id]).joined(separator: " › ")
            if id.isEmpty { r.errors.append("\(here): missing \"id\".") } else { seen[id, default: 0] += 1 }
            paths.insert((path + [id]).dropFirst().joined(separator: "/"))
            deepest = max(deepest, depth)
            let title = n["title"]?.string ?? ""
            if title.trimmingCharacters(in: .whitespaces).isEmpty { r.errors.append("\(here): missing \"title\".") }
            if title.count > maxTitle { r.warnings.append("\(here): title is \(title.count) characters (keep it under \(maxTitle)).") }
            if let d = n["done"], d.bool == nil { r.errors.append("\(here): \"done\" must be true or false.") }
            if let w = n["weight"] {
                if case .number(let s) = w, let v = Double(s), v > 0 {} else { r.errors.append("\(here): \"weight\" must be a positive number.") }
            }
            if let due = n["due"], due != .null {
                if due.string.flatMap({ Tracks.dueDate($0, calendar: calendar) }) == nil {
                    r.errors.append("\(here): can't read due \(due.serialized(.init(indent: nil, trailingNewline: false))) (use YYYY-MM-DD or YYYY-MM-DDTHH:MM).")
                }
            }
            let children = n["children"]?.array
            if n["children"] != nil && children == nil { r.errors.append("\(here): \"children\" must be a list.") }

            if let st = n["status"] {
                let ok: Bool
                switch st {
                case .string(let v): ok = ["open", "in-progress", "in progress", "dropped", "waiting"].contains(v.lowercased())
                case .object: ok = st["waiting"]?.string != nil || st["blocked"]?.string != nil || st["blockedBy"]?.string != nil
                default: ok = false
                }
                if !ok { r.errors.append("\(here): bad status (use \"in-progress\", \"dropped\", {\"waiting\": \"who\", \"until\": \"YYYY-MM-DD\"} or {\"blocked\": \"<address>\"}).") }
                if let until = st["until"]?.string, Tracks.dueDate(until, calendar: calendar) == nil {
                    r.errors.append("\(here): can't read waiting-until date \"\(until)\".")
                }
                if let by = st["blocked"]?.string ?? st["blockedBy"]?.string { refs.append((here, by)) }
            }
            switch n["after"] {
            case nil: break
            case .string(let s)?: refs.append((here, s))
            case .array(let a)?: for x in a { if let s = x.string { refs.append((here, s)) } else { r.errors.append("\(here): \"after\" entries must be addresses.") } }
            default: r.errors.append("\(here): \"after\" must be an address or a list of addresses.")
            }
            if let ev = n["evidence"] {
                if EvidenceRule(ev) == nil {
                    r.errors.append("\(here): bad evidence rule (needs a known \"type\" and its fields: canvas course+assignment, email query, sent to/subject, git repo+tag/branch or github+pr, file glob+min, url url+json/regex, calendar title).")
                } else if let rule = EvidenceRule(ev) {
                    if case let .url(_, _, _) = rule.kind, rule.target == nil, n["kind"]?.string == "task" {
                        r.warnings.append("\(here): url evidence without a \"target\" only shows a number; it never checks the task off.")
                    }
                    if case let .file(glob, _) = rule.kind, !glob.contains("/") {
                        r.errors.append("\(here): file evidence needs a path glob (e.g. ~/code/x/data/*.npz).")
                    }
                }
            }

            if let est = n["estimate"], !((est.int ?? 0) > 0 && (est.int ?? 0) <= 24 * 60) {
                r.errors.append("\(here): \"estimate\" must be whole minutes (1–1440).")
            }
            if let w = n["workType"] {
                if w.string.flatMap({ Effort.Kind(workType: $0) }) == nil {
                    r.errors.append("\(here): \"workType\" must be deep, admin, errand, social or moment.")
                }
            }
            if let o = n["outcome"], o.bool == nil { r.errors.append("\(here): \"outcome\" must be true or false.") }
            if let f = n["folder"], f.string.flatMap(TrackFolders.clean) == nil {
                r.errors.append("\(here): \"folder\" must be a relative path inside the track's folder (no /, ~ or ..).")
            }
            if let rm = n["remind"], rm.bool == nil { r.errors.append("\(here): \"remind\" must be true or false.") }
            if n["remind"]?.bool == true, n["due"] == nil { r.warnings.append("\(here): \"remind\" without a \"due\" never nudges.") }
            if let d = n["draft"], EmailDraft(d) == nil { r.errors.append("\(here): \"draft\" must be {\"id\", \"to\", \"subject\"} (written by Automate).") }
            if let p = n["plannedEvent"], PlannedEvent(p) == nil {
                r.errors.append("\(here): \"plannedEvent\" must be {\"id\", \"start\", \"end\"} (written by Automate).")
            }
            if n["kind"]?.string == "task", n["owner"]?.string == "me", n["done"]?.bool != true, n["estimate"] == nil,
               n["title"]?.string.flatMap(Scheduler.guessKind) == .deep {
                estimateMissing += 1
            }

            switch n["kind"]?.string {
            case "goal":
                let c = children ?? []
                if c.isEmpty { r.errors.append("\(here): a goal with no children (make it a task, or break it down).") }
                if c.count == 1 { r.warnings.append("\(here): a goal with one child (collapse it into that child).") }
                switch n["rule"] {
                case .string("all")?, .string("any")?: break
                case .object? where n["rule"]?["atLeast"]?.int != nil:
                    let k = n["rule"]?["atLeast"]?.int ?? 0
                    if k < 1 { r.errors.append("\(here): atLeast must be 1 or more.") }
                    if k > c.count { r.errors.append("\(here): needs at least \(k) of only \(c.count) parts.") }
                case nil: r.errors.append("\(here): missing \"rule\" (\"all\", \"any\" or {\"atLeast\": N}).")
                default: r.errors.append("\(here): bad rule (use \"all\", \"any\" or {\"atLeast\": N}).")
                }
                for child in c { walk(child, path: path + [id], depth: depth + 1) }
            case "task":
                tasks += 1
                if !(children ?? []).isEmpty { r.errors.append("\(here): a task with children (make it a goal).") }
                let owner = n["owner"]?.string ?? ""
                if !owners.contains(owner) { r.errors.append("\(here): owner must be me, claude or draft.") }
                let done = n["done"]?.bool ?? false
                let prompt = n["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !done, owner == "claude" || owner == "draft", prompt.isEmpty {
                    r.errors.append("\(here): open \(owner) task without a \"prompt\".")
                }
                let words = prompt.split(whereSeparator: { $0.isWhitespace }).count
                if words > maxPromptWords { r.warnings.append("\(here): prompt is \(words) words (keep it under \(maxPromptWords)).") }
                if creating, !done, Tracks.isOverdue(due: n["due"]?.string, done: false, now: now, calendar: calendar) {
                    r.warnings.append("\(here): open task already overdue (due \(n["due"]?.string ?? "")).")
                }
            default:
                r.errors.append("\(here): \"kind\" must be \"goal\" or \"task\".")
            }
        }
        if case .object = root {
            // The root's own kind/rule/children follow the goal rules too.
            walk(root, path: [], depth: 0)
        }
        // `after` / blocked-by: a path in this track must exist; other tracks can't be checked from here.
        for (here, ref) in refs {
            guard let a = NodeAddress(ref) else { r.errors.append("\(here): empty address in after/blocked."); continue }
            let inside = a.track == rootId ? a.path.joined(separator: "/") : ([a.track] + a.path).joined(separator: "/")
            if a.track == rootId || paths.contains(inside) {
                if !paths.contains(inside) { r.errors.append("\(here): \"\(ref)\" isn't a node in this track.") }
            } else {
                r.warnings.append("\(here): \"\(ref)\" points into another track (checked when it's in use).")
            }
        }
        for (id, count) in seen.sorted(by: { $0.key < $1.key }) where count > 1 {
            r.errors.append("Duplicate id \"\(id)\" (\(count) times): ids must be unique in a track.")
        }
        if creating, estimateMissing > 0 {
            r.warnings.append("\(rootId): \(estimateMissing) open `me` deep-work task(s) without an \"estimate\" (minutes): Automate will guess.")
        }
        if deepest > maxDepth { r.warnings.append("\(rootId): \(deepest) levels deep (the pattern stays within 2–4, 5 at most).") }
        if tasks > maxTasks { r.warnings.append("\(rootId): \(tasks) tasks (past ~70, keep far-off branches as goals with 1–3 first tasks).") }
        r.taskCount = tasks
        r.track = Tracks.decode(.object([("tracks", .array([root]))])).first
        if let t = r.track { r.warnings += shapeWarnings(t) }
        return r
    }

    /// First words of a task that make it a preparation step, not a way to reach a goal on its own.
    public static let prepVerbs: Set<String> = ["research", "list", "find", "draft", "decide", "look", "shortlist",
                                                "compile", "outline", "plan", "prep", "prepare", "brainstorm",
                                                "explore", "investigate", "scope", "map", "collect", "gather"]

    /// Whether a task title reads as a prep step ("Research student programs", "Look up deadlines").
    public static func isPrepTitle(_ title: String) -> Bool {
        let words = title.lowercased().split { !$0.isLetter }.map(String.init)
        guard let first = words.first else { return false }
        if first == "look" { return words.count > 1 && ["up", "into", "for", "at"].contains(words[1]) }
        return prepVerbs.contains(first)
    }

    /// Two shape rules for goals:
    /// - `any` / `atLeast` is only for alternative routes. Parts that are steps (a sibling `after` link, a prep-style
    ///   task, a Claude-owned task) mean one step would count as reaching the goal.
    /// - An outcome goal (won, accepted, paid…, or with evidence) needs something of the user's to close it: a `me`
    ///   task or an evidence rule. With only claude/draft tasks under it, it stops at "prepared".
    public static func shapeWarnings(_ t: Track) -> [String] {
        var out: [String] = []
        func walk(_ n: TrackNode, _ path: [String]) {
            guard !n.isTask else { return }
            let here = ([t.id] + path).joined(separator: " › ")
            let live = n.children.filter { !$0.isDropped }
            if n.rule != .all, live.count > 1 {
                let ids = Set(live.map(\.id))
                var steps: [String] = []
                for c in live {
                    let sib = c.after.compactMap { ref -> String? in
                        let last = ref.split(separator: "/").last.map(String.init) ?? ref
                        return ids.contains(last) && last != c.id ? last : nil
                    }
                    if let s = sib.first {
                        steps.append("\(c.id) comes after \(s)")
                    } else if c.isForClaude {
                        steps.append("\(c.id) is Claude's (\(c.owner))")
                    } else if c.isTask, isPrepTitle(c.title) {
                        steps.append("\(c.id) is a prep step")
                    }
                }
                if !steps.isEmpty {
                    out.append("\(here): rule \"\(n.rule == .any ? "any" : "atLeast")\" is for alternative routes, but "
                               + steps.prefix(3).joined(separator: "; ") + (steps.count > 3 ? "; …" : "")
                               + ". One step would count as reaching it: use \"all\" ending in the outcome task (owner me), "
                               + "or make each route its own goal.")
                }
            }
            if Tracks.isOutcome(n), n.evidence == nil, !n.done, !hasOwnTask(n) {
                out.append("\(here): an outcome goal (\"\(n.title)\") with only Claude prep under it: it can't be won by prep. "
                           + "Add the outcome step as a `me` task (e.g. \"Get accepted…\") or an evidence rule.")
            }
            for c in n.children { walk(c, path + [c.id]) }
        }
        walk(t.root, [])
        return out
    }

    /// A live `me` task anywhere under it.
    static func hasOwnTask(_ n: TrackNode) -> Bool {
        n.children.contains { c in !c.isDropped && (c.isTask ? !c.isForClaude : (c.done || hasOwnTask(c))) }
    }

    // MARK: Command line

    /// `Automate --lint-track <file>`: prints the outline, progress, errors and warnings. Exit code 0 = no errors,
    /// 1 = errors, 2 = couldn't read the file. Returns nil when the arguments aren't for this.
    public static func commandLine(_ args: [String], now: Date = Date()) -> (output: String, code: Int32)? {
        guard let i = args.firstIndex(of: "--lint-track") else { return nil }
        guard i + 1 < args.count else { return ("Usage: Automate --lint-track <file.json>", 2) }
        let path = (args[i + 1] as NSString).expandingTildeInPath
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return ("Can't read \(path)", 2) }
        let reports = lint(text: text, creating: !args.contains("--in-use"), now: now)
        var out: [String] = []
        for r in reports {
            if let t = r.track {
                out.append("\(t.name) [\(t.id)] · \(t.group) · \(Int((Tracks.progress(t) * 100).rounded()))% done · "
                           + "\(r.taskCount) tasks")
                out += outline(t, levels: 2).map { "  " + $0 }
            }
            out += r.errors.map { "ERROR    " + $0 }
            out += r.warnings.map { "WARNING  " + $0 }
            out.append(r.errors.isEmpty ? (r.warnings.isEmpty ? "OK: no errors or warnings." : "OK: no errors, \(r.warnings.count) warning(s).")
                       : "FAILED: \(r.errors.count) error(s), \(r.warnings.count) warning(s). Fix every error.")
        }
        return (out.joined(separator: "\n"), reports.contains { !$0.errors.isEmpty } ? 1 : 0)
    }

    /// "Problem sets strong [all 3] 78%" lines, indented by level.
    public static func outline(_ t: Track, levels: Int) -> [String] {
        var lines: [String] = []
        func walk(_ n: TrackNode, level: Int) {
            for c in n.children {
                let pad = String(repeating: "  ", count: level)
                if c.isTask {
                    lines.append(pad + (c.done ? "[x] " : "[ ] ") + c.title + (c.due.map { " (\($0))" } ?? ""))
                } else {
                    lines.append(pad + "\(c.title) [\(c.rule.label(parts: c.children.count))] "
                                 + "\(Int((Tracks.progress(c) * 100).rounded()))%")
                    if level + 1 < levels { walk(c, level: level + 1) }
                }
            }
        }
        lines.append("\(t.root.title) [\(t.root.rule.label(parts: t.root.children.count))]")
        walk(t.root, level: 1)
        return lines
    }
}

/// `Automate --track-set <address> <key> <json>`: change one field of one node in tracks.json, in place (the same
/// minimal edit the Tracks page makes). `null` removes the key. Exit 0 = done, 1 = refused, 2 = bad arguments.
public enum TrackSetCommand {
    /// Keys a one-field edit may not touch (they'd change the tree's shape or identity).
    public static let protectedKeys: Set<String> = ["id", "kind", "children", "milestones", "tasks"]

    public static func commandLine(_ args: [String], file: URL) -> (output: String, code: Int32)? {
        guard let i = args.firstIndex(of: "--track-set") else { return nil }
        guard i + 3 < args.count else { return ("Usage: Automate --track-set <track/id/…> <key> <json value, or null>", 2) }
        guard let a = NodeAddress(args[i + 1]) else { return ("Bad address \(args[i + 1])", 2) }
        let key = args[i + 2]
        guard !protectedKeys.contains(key) else { return ("Refused: \(key) changes the tree's shape; stage a re-plan instead.", 1) }
        let raw = args[i + 3]
        let value: OrderedJSON?
        if raw == "null" { value = nil } else {
            guard let v = try? OrderedJSON.parse(raw) else { return ("The value must be JSON (strings in quotes): \(raw)", 2) }
            value = v
        }
        if key == "evidence", let value, EvidenceRule(value) == nil { return ("Refused: that isn't a valid evidence rule.", 1) }
        do {
            let fileOut = try Tracks.update(file) { try Tracks.setFields([(key, value)], track: a.track, path: a.path, in: &$0) }
            let title = fileOut.tracks.node(at: a)?.title ?? a.description
            return ("OK: \(a.description) (\(title)) \(value == nil ? "– removed \(key)" : "\(key) = \(raw)")", 0)
        } catch {
            return ("Refused: \(error)", 1)
        }
    }
}
