import Foundation

/// Builds a track the way approved tracks are built, in a thread ("track architect"): from a big goal (or
/// an existing track to re-plan) to a version 2 goal tree, staged in `tracks/staging/<id>.json` for the Tracks page
/// to accept. The thread never edits tracks.json itself.
public enum TrackArchitect {
    /// The pattern, embedded so the app doesn't depend on the file. KEEP IN SYNC with the human copy,
    /// `<Automate data>/tracks/TRACK-PATTERN.md` (TrackArchitectTests checks they match when that file exists).
    public static let pattern = """
# How a track is built (the pattern)

Derived from a set of approved real tracks (classes, a startup, research, a job hunt, side projects). Format: SCHEMA-v2.md. Every new or re-planned track follows this.

## 1. Start from the vision, not the to-do list
- The root is the big outcome, stated as a finished state: "A in Algorithms", "Get research at a university lab",
  "A locked-in early career", "garden: a hardware startup worth $10M+",
  "Ran a marathon under 4 hours".
- `vision` = one sentence of the long-term why. `standing` = one line of hard facts with numbers (scores, counts,
  what's live, what's sent). `goalDate` = when the root is judged (null only for open-ended visions).

## 2. Level 1 = the 2–6 pillars that together make the vision true
- Ask: "if all of these were done, would the root be true?" If yes, rule `all`. If any one is enough, rule `any`.
- Typical pillars: for a class, coursework / participation / final; for a company, product / traction / revenue /
  funding / team / moat; for a career, the offer(s) / the pipeline / the materials / the network / interview readiness.
- Weight pillars by how much of the outcome they carry (1–4). Keep weights small integers.

## 3. Alternatives are `any` goals, and every path ends in the outcome itself
- Labs, offers, programs, launch channels, funding routes, go/no-go decisions: one success is enough → `any`.
- Each alternative is its own `all` goal whose last task is the outcome step only the user can close
  ("Get the offer and accept it", "Lab says yes", "Grant funded"). Under `any`, the furthest path shows.
- "N of M is the real bar" → `{"atLeast": N}` (e.g. 2 of 4 paid programs).
- A decision (go/no-go, which option) is an `any` goal with one branch per answer, each ending in a concrete step.
- `any`/`atLeast` children are ROUTES only: sibling goals, or tasks that each reach the goal on their own. Never put
  steps under `any` (prep like research/list/find/draft/decide/look up, `claude` tasks, or a child with `after` on a
  sibling): one prep step would mark the goal won. Steps go in an `all` goal that ends in the outcome task.
- Outcome goals (won, accepted, raised, paid, hired, launched, funded…, or with `evidence`) need a `me` outcome task or
  an evidence rule. Claude's prep alone stops them at "prepared" (counts at most 50%), never 100%.

## 4. Break down until every leaf is a task
- A leaf passes if the user could do it without asking "what does that mean?". "Improve X" fails; "Redo PS6 written
  from the solutions" passes. Hard is fine; vague is not.
- Depth: 2–4 levels below the root (5 only for very wide tracks). A goal with one child collapses into that child.
- Size: classes 15–25 tasks; big visions 30–70. Past ~70, keep far-future branches as goals with 1–3 first tasks.

## 5. Near-term concrete and dated, far-term sketched
- The next 4–6 weeks: dated tasks (`YYYY-MM-DDTHH:MM` when it's a real calendar slot, date-only otherwise), placed in
  slots he actually has (check his calendar / existing tracks; don't stack 5 things on one evening).
- Further out: goals with "Decide…", "Draft…", "Shortlist…" first tasks; dates optional.
- Recurring habits (weekly sweep, daily post) become a few dated instances, not one undated task.

## 6. Reality first: mark what's done
- Finished work becomes done tasks or done goals, with the fact in the title when useful ("Midterm (90.5/90)",
  "Application submitted (confirmation 11/15)"). Progress must reflect reality on day one; never mark done without evidence
  (memory files, emails, Gradescope/Canvas, git, the user saying so).

## 7. Owners
- `me`: anything that sends, submits, posts, buys, pushes, signs, attends, or decides.
- `draft`: Claude prepares it (an email, a post, a form answer), he approves and sends.
- `claude`: unattended work a thread can finish on this Mac (research, code, analysis, prep docs). Every open `claude`
  or `draft` task has a `prompt`: the exact first message for a new thread, under 60 words, naming files/paths and
  saying what not to do (send/post/push).

## 8. Plain, checkable wording
- Titles under 60 characters, verb-first for tasks, outcome-phrased for goals. No hype words.
- `why` (optional, one line) on goals whose link to the parent isn't obvious.

## 9. Hand back judgment calls
- After drafting, list the choices the user should confirm: anything marked done on weak evidence, invented dates or
  weights, branches he never asked for, overlaps with other tracks, and anything that conflicts with his rules
  (e.g. "remote roles only"). Never silently add a commitment he didn't make.

## 10. Let it check itself; say what it waits on
- When a task's completion is externally checkable, give it an `evidence` rule so Automate checks it off itself
  (read-only): Canvas `{"type": "canvas", "course": <id>, "assignment": <id>}` (look the ids up, don't guess),
  a Gmail query `{"type": "email", "query": "..."}` or a sent email `{"type": "sent", "to": "...", "subject": "..."}`,
  git `{"type": "git", "repo": "~/code/x", "tag": "v1.2"}` or `{"type": "git", "github": "owner/repo", "pr": 27}`,
  a file count `{"type": "file", "glob": "~/x/data/*.npz", "min": 40}`, a public number
  `{"type": "url", "url": "...", "json": "a.b", "target": 100}`, or a calendar event
  `{"type": "calendar", "title": "..."}` (asks him to confirm). Goals can carry one too (e.g. a PR merged).
- Order with `after`: a task that can't start until another node is done lists it (`"after": ["track/goal/task"]`);
  only unblocked tasks count as next.
- `status` for what isn't plain open: `"in-progress"`, `{"waiting": "Sam", "until": "YYYY-MM-DD"}`,
  `{"blocked": "<address>"}`, `"dropped"` (kept for the record, left out of progress).

## 11. Say how long his tasks take
- Every open `me` task expected to take over 30 minutes gets `estimate` (minutes, honest, rounded to 15) and
  `workType`: `deep` (proofs, psets, writing, demos: planned in 60–180 min afternoon/evening blocks), `admin` (emails,
  forms: 15–45 min), `errand`, `social`, or `moment` (happens at a set time: in class, ask in person, a call, exam,
  meeting, presentation; never planned, and Automate asks "Did it happen?" once its time passes).
  Without them Automate guesses from the title and marks the guess.
- Big work is several tasks (≤ 3 h each), not one 8-hour task.
- Automate writes `plannedEvent` ({id, start, end}) when a task gets a calendar block; don't write it yourself.
"""

    /// The v2 file format in brief (the full copy is `<Automate data>/tracks/SCHEMA-v2.md`).
    public static let schema = """
    A staged file is ONE track object: a goal node plus track fields.
    Track: {"id", "kind": "goal", "title", "rule", "children": [...], "group": "school"|"active"|"parked",
      "project": "<Automate project name>" or null, "vision": "one sentence", "goalDate": "YYYY-MM-DD" or null,
      "standing": "one line of facts with numbers"}
    Goal: {"id": "kebab-id", "kind": "goal", "title", "rule": "all" | "any" | {"atLeast": N}, "why"?: "one line",
      "due"?: "YYYY-MM-DD" or "YYYY-MM-DDTHH:MM", "weight"?: 1 (counts among siblings under an "all" parent),
      "children": [Goal | Task, ...]}
    Task: {"id", "kind": "task", "title": "verb-first", "owner": "me" | "claude" | "draft", "due"?, "done": false,
      "weight"?: 1, "prompt"?: "exact first message for a new thread, under 60 words (required for open
      claude/draft tasks)", "threadId"?: "set by Automate"}
    Optional on any node: "evidence": {"type": "canvas"|"email"|"sent"|"git"|"file"|"url"|"calendar", ...} (see
      pattern section 10), "after": ["<address>", ...], "status": "in-progress" | "dropped" |
      {"waiting": "<who>", "until": "YYYY-MM-DD"} | {"blocked": "<address>"}. Automate writes "doneBy"/"proof".
    On `me` tasks over 30 min: "estimate": <minutes>, "workType": "deep"|"admin"|"errand"|"social"|"moment".
      Automate writes "plannedEvent" {id, start, end} for calendar blocks.
    Addresses: "<track id>/<id>/<id>" (or a path inside the same track).
    Progress: task = done ? 1 : 0; all = weighted mean; any = best child; atLeast N = sum of the N best / N;
      dropped parts don't count; an outcome goal moved only by claude/draft tasks counts at most 50% ("prepared").
      Optional on a goal: "outcome": true | false (overrides the guess from its title words and evidence).
    Ids must be unique within the track.
    """

    public enum Mode: Equatable, Sendable {
        case new
        /// Re-plan the track with this id (it's in tracks.json).
        case replan(trackId: String)
    }

    public struct Request: Equatable, Sendable {
        public var goal: String
        public var group: String
        /// The Automate project's name (nil = research thread).
        public var project: String?
        public var notes: String
        public var mode: Mode

        public init(goal: String, group: String, project: String?, notes: String = "", mode: Mode = .new) {
            self.goal = goal; self.group = group; self.project = project; self.notes = notes; self.mode = mode
        }
    }

    /// Paths and commands the thread needs.
    public struct Context: Sendable {
        public var tracksFile: URL
        public var stagingDir: URL
        /// The command that lints a staged file (`<Automate binary> --lint-track`).
        public var lintCommand: String
        /// The project's memory file and folder, if it's in a project.
        public var memoryFile: URL?
        public var projectFolder: URL?
        public var now: Date

        public init(tracksFile: URL, stagingDir: URL, lintCommand: String, memoryFile: URL? = nil,
                    projectFolder: URL? = nil, now: Date = Date()) {
            self.tracksFile = tracksFile; self.stagingDir = stagingDir; self.lintCommand = lintCommand
            self.memoryFile = memoryFile; self.projectFolder = projectFolder; self.now = now
        }
    }

    /// `Automate --track-pattern`: prints the pattern and the format, for threads asked to build a track.
    public static func commandLine(_ args: [String]) -> String? {
        args.contains("--track-pattern") ? pattern + "\n\n# Format\n" + schema : nil
    }

    /// A short kebab-case id from a goal ("Get research at a university lab" → "get-research-at-a-university-lab").
    public static func suggestedId(for goal: String) -> String {
        let words = goal.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        let parts = String(words).split(separator: " ").prefix(6)
        let id = parts.joined(separator: "-")
        return id.isEmpty ? "new-track" : String(id.prefix(40))
    }

    /// The first message of a track-building thread.
    public static func prompt(_ r: Request, context c: Context) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE, yyyy-MM-dd HH:mm"
        let id: String
        var task: [String] = []
        switch r.mode {
        case .new:
            id = suggestedId(for: r.goal)
            task.append("Build a NEW track for this big goal: \(r.goal)")
        case .replan(let trackId):
            id = trackId
            task.append("RE-PLAN the existing track `\(trackId)` in \(c.tracksFile.path). Read it first (it may still be "
                + "in the old milestones → tasks format). Big goal: \(r.goal)")
            task.append("Keep the id `\(trackId)`. For every node you keep, keep its id, its `done` and its `threadId` "
                + "exactly; give new nodes new ids. Don't drop finished work: it's evidence of progress.")
        }
        task.append("Group: \(r.group). Project: \(r.project.map { "\"\($0)\" (threads for its tasks start there)" } ?? "null (research threads)").")
        let notes = r.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { task.append("\(UserName.Name)'s notes:\n" + notes) }

        var read = ["- \(c.tracksFile.path): his other tracks (avoid overlaps and evenings already full of dated tasks)."]
        if let m = c.memoryFile { read.append("- \(m.path): this project's memory (decisions, status, what's done).") }
        if let p = c.projectFolder {
            read.append("- Key docs in \(p.path): README, CLAUDE.md, plans/notes/TODO files, recent git log. Read, don't edit.")
        }
        read.append("- His calendar, if you have the Google Calendar tools (list events for the next 6 weeks): put "
            + "dated tasks in free slots. If you don't have them, say so and date tasks conservatively.")
        read.append("- Anything else on this Mac that is evidence of what's already done (emails/files he points to).")

        let file = c.stagingDir.appendingPathComponent("\(id).json").path
        return """
        You are the track architect. \(task.joined(separator: "\n"))

        Now: \(f.string(from: c.now)).

        Read first:
        \(read.joined(separator: "\n"))

        Then build a version 2 goal tree that follows the pattern below exactly, and:
        1. Write it to \(file) as ONE track object (format below). Create the folder if needed.
        2. Run: \(c.lintCommand) "\(file)"
           Fix every ERROR and run it again until it reports none. Fix warnings too unless you have a reason (say it).
        3. Reply with: the outline the linter printed, the computed % done, and a short "Please confirm" list of
           judgment calls (pattern section 9). He accepts or discards it on Automate's Tracks page.

        Never edit \(c.tracksFile.path) yourself, and don't touch other files in \(c.stagingDir.path).

        # The pattern
        \(pattern)

        # Format
        \(schema)
        """
    }
}
