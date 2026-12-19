import Foundation

/// A nudge a thread set for you ("let's do this after break", "in three hours"). At its time Automate texts it to
/// your phone as "URGENT: …" (and posts a Mac notification); replying to that text continues the thread.
/// Threads write one small file per reminder into `reminders-new/`; Automate imports it into `reminders.json`.
public struct Reminder: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// The file's name without `.md`: writing the same name again (from the same thread) moves or cancels it.
    public var name: String
    public var text: String
    public var due: Date
    public var threadId: UUID?
    public var createdAt: Date
    public var sentAt: Date?

    public init(name: String, text: String, due: Date, threadId: UUID?, createdAt: Date = Date()) {
        self.id = UUID()
        self.name = name
        self.text = text
        self.due = due
        self.threadId = threadId
        self.createdAt = createdAt
        self.sentAt = nil
    }
}

public enum Reminders {
    public static let prefix = "URGENT: "
    /// Sent reminders stay listed this long.
    public static let keepSent: TimeInterval = 7 * 86400

    /// What a reminder file asks for.
    public enum Request: Equatable, Sendable {
        case set(Reminder)
        case cancel(name: String, threadId: UUID?)
    }

    public struct ParseError: Error, Equatable, Sendable {
        public var message: String
    }

    /// Read a file a thread wrote. `created` is when it was written (what `in:` counts from).
    ///
    ///     ---
    ///     in: 3h              # or  at: 2026-11-14 17:30  /  at: 17:30
    ///     thread: <uuid>
    ///     ---
    ///     Finish the Photon retry change.
    public static func parse(_ text: String, name: String, created: Date,
                             calendar: Calendar = .current) -> Result<Request, ParseError> {
        let (meta, body) = Frontmatter.parse(text)
        let threadId = meta["thread"]?.string.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
        if meta["cancel"]?.bool == true { return .success(.cancel(name: name, threadId: threadId)) }
        let message = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return .failure(ParseError(message: "it has no text")) }
        let due: Date
        if let rel = meta["in"]?.string, !rel.isEmpty {
            guard let seconds = duration(rel) else {
                return .failure(ParseError(message: "couldn't read `in: \(rel)` (use e.g. 45m, 3h, 1h30m, 2d)"))
            }
            due = created.addingTimeInterval(seconds)
        } else if let at = meta["at"]?.string, !at.isEmpty {
            guard let date = clockTime(at, after: created, calendar: calendar) else {
                return .failure(ParseError(message: "couldn't read `at: \(at)` (use YYYY-MM-DD HH:MM or HH:MM)"))
            }
            due = date
        } else {
            return .failure(ParseError(message: "it has no time (add `in:` or `at:`)"))
        }
        // Keep phone texts short: the first few lines are plenty for a nudge.
        let short = message.count > 600 ? String(message.prefix(600)) + "…" : message
        return .success(.set(Reminder(name: name, text: short, due: due, threadId: threadId, createdAt: created)))
    }

    /// "45m", "3h", "1h30m", "2d", "90 min", "in 3 hours", "1.5h" → seconds.
    public static func duration(_ raw: String) -> TimeInterval? {
        var s = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("in ") { s.removeFirst(3) }
        let units: [(names: [String], seconds: Double)] = [
            (["d", "day", "days"], 86400),
            (["h", "hr", "hrs", "hour", "hours"], 3600),
            (["m", "min", "mins", "minute", "minutes"], 60),
            (["s", "sec", "secs", "second", "seconds"], 1),
        ]
        var total = 0.0
        var number = ""
        var unit = ""
        var sawAny = false
        func flush() -> Bool {
            guard !number.isEmpty else { return unit.isEmpty }
            guard let n = Double(number) else { return false }
            let u = unit.isEmpty ? "m" : unit // a bare number means minutes
            guard let match = units.first(where: { $0.names.contains(u) }) else { return false }
            total += n * match.seconds
            number = ""; unit = ""; sawAny = true
            return true
        }
        for ch in s {
            if ch.isNumber || ch == "." {
                if !unit.isEmpty { guard flush() else { return nil } }
                number.append(ch)
            } else if ch.isLetter {
                guard !number.isEmpty else { return nil }
                unit.append(ch)
            } else if ch == " " || ch == "," {
                continue
            } else {
                return nil
            }
        }
        guard flush(), sawAny, total > 0 else { return nil }
        return total
    }

    /// "2026-11-14 17:30" (or with a T), or "17:30" = the next time the clock shows it after `after`.
    public static func clockTime(_ raw: String, after: Date, calendar: Calendar = .current) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "T", with: " ")
        let full = DateFormatter()
        full.locale = Locale(identifier: "en_US_POSIX")
        full.calendar = calendar
        full.timeZone = calendar.timeZone
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd H:mm"] {
            full.dateFormat = format
            if let d = full.date(from: s) { return d }
        }
        let parts = s.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m)
        else { return nil }
        return calendar.nextDate(after: after, matching: DateComponents(hour: h, minute: m, second: 0),
                                 matchingPolicy: .nextTime)
    }

    /// The text that goes to your phone. Late ones (the Mac was asleep) say when they were due.
    public static func phoneText(_ r: Reminder, now: Date = Date()) -> String {
        var text = prefix + r.text
        if now.timeIntervalSince(r.due) > 5 * 60 {
            let f = DateFormatter()
            f.dateFormat = Calendar.current.isDate(r.due, inSameDayAs: now) ? "h:mm a" : "EEE MMM d, h:mm a"
            text += " (was due \(f.string(from: r.due)))"
        }
        return text
    }

    /// Apply a request to the list: set replaces an unsent reminder of the same name from the same thread.
    public static func apply(_ request: Request, to list: inout [Reminder]) {
        switch request {
        case .set(let r):
            list.removeAll { $0.sentAt == nil && $0.name == r.name && $0.threadId == r.threadId }
            list.append(r)
        case .cancel(let name, let threadId):
            list.removeAll { $0.sentAt == nil && $0.name == name && $0.threadId == threadId }
        }
        list.sort { $0.due < $1.due }
    }

    /// Told to every thread (when threads may set up loops and reminders).
    public static func threadPrompt(dir: URL, threadId: UUID) -> String {
        """
        Reminders: when the user wants to come back to something later ("remind me…", "let's do this after break",
        "in three hours", "tonight", "tomorrow morning"), or you think a nudge later would clearly help them (you
        agreed to pick something up later, they're waiting on something), set a reminder. Don't write a loop for
        this. Write a file to \(dir.path)/<short-kebab-name>.md:

        ---
        in: 3h                     # 45m, 3h, 1h30m, 2d (counts from now)  — or —  at: YYYY-MM-DD HH:MM (24-hour, local)
        thread: \(threadId.uuidString)
        ---
        One short line to the user saying what to do ("Back to the Photon retry change: finish the tests.").

        At that time Automate texts it to the user's phone as "URGENT: <your line>" (and shows a Mac notification);
        replying to that text continues this thread. Run `date` first if you need the current time for `at:`. If they
        give no exact time ("after break", "later"), pick a sensible one yourself. Always say in your reply when it
        will go off. To move one, write the same file name again; to cancel it, write it with `cancel: true`. Automate
        picks it up when your reply ends.
        """
    }
}
