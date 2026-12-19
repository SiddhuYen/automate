import Foundation

/// "Message Automate": anything the user texts (not as a reply to a thread's text) or types in a capture box goes to
/// one persistent coordinator thread, the Automate Inbox, which classifies it and acts on it (calendar, tracks,
/// reminders, node notes, work handed to project threads, answers). Each capture is kept with its outcome.
public struct Capture: Codable, Identifiable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Waiting for the Inbox thread (it's busy with an earlier one).
        case waiting
        case processing
        case done
        case failed
        /// From the email router: important, but it couldn't be matched to a node. Waits for you to file it.
        case toFile
    }

    public var id: UUID
    public var text: String
    /// "app", or the phone channel it came by ("photon", "telegram", "imessage").
    public var source: String
    public var receivedAt: Date
    public var status: Status
    /// What was done, one line each ("→ calendar: …").
    public var outcome: [String]
    public var finishedAt: Date?
    public var error: String?
    /// The node the router guessed (for "toFile").
    public var suggest: String?

    public init(text: String, source: String, receivedAt: Date = Date()) {
        self.id = UUID()
        self.text = text
        self.source = source
        self.receivedAt = receivedAt
        self.status = .waiting
        self.outcome = []
    }

    public var shortId: String { String(id.uuidString.prefix(8)).lowercased() }
    public var cameByText: Bool { source != "app" }
}

public enum Captures {
    public static let threadTitle = "Automate Inbox"
    /// Kept this long (the list on the Inbox page).
    public static let keep: TimeInterval = 30 * 86400
    public static let marker = "[Capture "

    /// The message the Inbox thread gets for a capture.
    public static func message(_ c: Capture, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE yyyy-MM-dd HH:mm"
        let how = c.cameByText ? "texted from his phone" : "typed in Automate"
        return "\(marker)\(c.shortId) · \(how) · \(f.string(from: c.receivedAt))]\n\(c.text)"
    }

    /// Which capture a message is (its short id), if it's one.
    public static func shortId(inMessage text: String) -> String? {
        guard text.hasPrefix(marker) else { return nil }
        let id = text.dropFirst(marker.count).prefix(8)
        return id.count == 8 && id.allSatisfy(\.isHexDigit) ? String(id) : nil
    }

    /// The "→ …" (and "✗ …") lines of the Inbox thread's reply; if it wrote none, its first two lines.
    public static func outcome(fromReply reply: String) -> [String] {
        let lines = reply.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let marked = lines.map { $0.hasPrefix("- ") || $0.hasPrefix("* ") ? String($0.dropFirst(2)) : $0 }
            .filter { $0.hasPrefix("→") || $0.hasPrefix("->") || $0.hasPrefix("✗") }
            .map { $0.hasPrefix("->") ? "→" + $0.dropFirst(2) : $0 }
        if !marked.isEmpty { return Array(marked.prefix(12)) }
        return Array(lines.filter { !$0.isEmpty }.prefix(2)).map { $0.count > 200 ? String($0.prefix(199)) + "…" : $0 }
    }

    /// Calendar mode: whether the Inbox (and, later, the scheduler) may put blocks it came up with on the calendar.
    public enum CalendarMode: String, Codable, Sendable, CaseIterable {
        /// Events he states are created; blocks Automate invents are only suggested.
        case suggest
        /// Invented blocks are created too (tagged [Automate]).
        case auto
    }

    public struct Context: Sendable {
        public var tracksFile: URL
        public var notesDir: URL
        public var stagingDir: URL
        public var app: String
        /// Memory files of his projects and life areas (name, path).
        public var memoryFiles: [(name: String, path: String)]
        public var calendarMode: CalendarMode
        public var now: Date

        public init(tracksFile: URL, notesDir: URL, stagingDir: URL, app: String,
                    memoryFiles: [(name: String, path: String)], calendarMode: CalendarMode, now: Date = Date()) {
            self.tracksFile = tracksFile; self.notesDir = notesDir; self.stagingDir = stagingDir; self.app = app
            self.memoryFiles = memoryFiles; self.calendarMode = calendarMode; self.now = now
        }
    }

    /// The Inbox thread's own instructions (added to its system prompt, next to the coordinator, reminders and
    /// tracks notes every thread gets).
    /// - intro: who the thread is and what its messages are (default: the Automate Inbox and its "[Capture …]" messages).
    public static func systemPrompt(_ c: Context, intro: String? = nil) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE yyyy-MM-dd HH:mm zzz"
        let memories = c.memoryFiles.isEmpty ? "  (none)" : c.memoryFiles.map { "  - \($0.name): \($0.path)" }.joined(separator: "\n")
        let invented = c.calendarMode == .auto
            ? "Blocks you come up with yourself (prep time, work sessions): create them too, title starting \"[Automate] \"."
            : "Blocks you come up with yourself (prep time, work sessions): DON'T create them; list each as \"→ suggested block: …\" for him to approve."
        let now = f.string(from: c.now)
        let defaultIntro = """
        You are the Automate Inbox: \(UserName.name)'s one place to drop anything. Each message starting with "\(marker)" is \
        something he texted or typed. Now: \(now). Process each one fully without asking, unless it's \
        truly ambiguous (then do the safe part and ask one short question).
        """
        return """
        \(intro ?? defaultIntro)

        1. Classify it (often several at once): calendar event, task for a track, reminder, fact/note for a track node, \
        request for work, question.
        2. Act:
        - Calendar: use the Google Calendar tools. Events he states himself (a class, a session, a meeting at a time he \
        gave): create them (default 1 hour; resolve "tmrw", weekdays etc. from now; put "track: <node address>" in the \
        description when one fits). \(invented) If you have no calendar tools, say so in the reply ("✗ calendar: no \
        calendar tools in this thread") and do the rest. \(Bids.deleteRule)
        - Tracks: his goals are in \(c.tracksFile.path). Add a task under the goal it serves, or check one off, editing \
        only that node (see the tracks note). A big new goal isn't a task: stage a new track by the pattern \
        (`\(c.app) --track-pattern`) in \(c.stagingDir.path)/<id>.json and lint it (`\(c.app) --lint-track <file>`).
        - Reminders: for "remind me…" / nudges, write a reminder file (see the reminders note).
        - Facts: append to the node's notes in \(c.notesDir.path)/<track>/<id>/<id>.md (format: \
        `## YYYY-MM-DD HH:MM · fact · inbox` then the fact).
        - Work (prep, research, drafting, code): hand it to a thread with a dispatch task file (see the coordinator \
        note): pick the right project (or none for research), set "track" to the node it serves, and make the message \
        self-contained: what to make, the facts from his message, which memory file(s) to read (e.g. a student's \
        notes in the tutoring memory), and where to save the result. Prep that needs a calendar slot gets one per the \
        calendar rule above.
        - Questions: answer them (briefly).
        - Evening check-in replies (the message says so and lists what was open today): check off what he says he \
        finished, append a short handoff (Done / Next) to those nodes' notes, and for what slipped remove its \
        `plannedEvent` (Automate plans it again) or, for something at a set time, set its new `due`. Reply in 2-4 lines.
        Never send emails or messages, submit, buy or post: draft only (a Gmail draft is fine) and say it's a draft.

        His memory files (projects and life areas; read the ones that matter before acting):
        \(memories)

        3. Reply ONLY with what you did, one line each, starting "→ " (or "✗ " for what failed or needs him), e.g.
        → calendar: SAT English class, Tue Nov 18 3:00–4:00 PM
        → tracks: tutoring/sat-english › added "Prep lesson 5 (reading inference)", due Tue 2 PM
        → thread: "Prep SAT English lesson 5" started (research)
        → reminder: Tue 2:30 PM "Leave for SAT class"
        → note: tutoring/sat-english: "Student wants more grammar drills"
        → answer: <short answer>
        Keep it under 8 lines: it's texted back to his phone when the capture came by text. When a dispatched thread \
        reports back, just add a line or two if there's something he needs (e.g. "→ prep ready: <file>").
        """
    }

    /// Drop finished captures older than `keep`.
    public static func pruned(_ list: [Capture], now: Date = Date()) -> [Capture] {
        list.filter { $0.status == .waiting || $0.status == .processing || now.timeIntervalSince($0.receivedAt) < keep }
    }
}
