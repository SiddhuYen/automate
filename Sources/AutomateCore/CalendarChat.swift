import Foundation

// The Calendar tab's chat: every message there starts its own coordinator thread (titled from the message), instead of
// one long Inbox conversation. What they share is one memory file, <data>/calendar-chat/memory.md: his standing
// preferences, open follow-ups and a log of recent decisions. Every new calendar thread reads it in its prompt, and
// each turn ends with a 1–2 line handoff in it (written by the thread, or by Automate when it didn't). Past ~1,500
// words the oldest handoffs are folded into a short summary. Priorities stay in tracks/priorities.md (linked, not copied).

public enum CalendarChat {
    public static let wordLimit = 1500
    /// Handoffs kept word for word when folding (the rest go into the summary).
    public static let keepRecent = 12

    public enum Section: String, CaseIterable, Sendable {
        case standing = "Standing preferences"
        case followUps = "Open follow-ups"
        case recent = "Recent decisions and handoffs (newest last)"
        case earlier = "Earlier (summary)"
    }

    public static func template(priorities: URL) -> String {
        """
        # Calendar chat memory

        Shared by every thread started from the Calendar tab: read it before acting, add to it as you go. What matters \
        most right now (priorities) lives in \(priorities.path), not here.

        ## \(Section.standing.rawValue)
        - No work blocks past midnight Sun–Thu (sleep reset); Fri/Sat nights until 01:30. (2026-11-19)
        - Delete calendar events one at a time; for a recurring event only that day's instance, never the series. (2026-11-19)
        - Blocks that replace one of his own events are approved by him one at a time. (2026-11-19)

        ## \(Section.followUps.rawValue)

        ## \(Section.recent.rawValue)

        ## \(Section.earlier.rawValue)

        """
    }

    // MARK: Reading and writing sections

    /// The body lines of a section (between its heading and the next "## ").
    public static func lines(of section: Section, in text: String) -> [String] {
        guard let r = text.range(of: "## " + section.rawValue) else { return [] }
        let after = text[r.upperBound...]
        let body = after.range(of: "\n## ").map { after[..<$0.lowerBound] } ?? after
        return body.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The text with a section's body replaced (the section is added at the end if missing).
    public static func replacing(_ section: Section, with body: [String], in text: String) -> String {
        let heading = "## " + section.rawValue
        let block = heading + "\n" + body.joined(separator: "\n") + (body.isEmpty ? "" : "\n")
        guard let r = text.range(of: heading) else {
            return text.trimmingCharacters(in: .newlines) + "\n\n" + block
        }
        let after = text[r.lowerBound...]
        let end = after.dropFirst(heading.count).range(of: "\n## ").map { $0.lowerBound } ?? text.endIndex
        let rest = text[end...]
        return String(text[..<r.lowerBound]) + block + (rest.isEmpty ? "" : "\n" + rest.drop { $0 == "\n" })
    }

    public static func words(_ text: String) -> Int {
        text.split { $0.isWhitespace }.count
    }

    static func stamp(_ d: Date, calendar cal: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    /// Append one handoff line to "Recent decisions and handoffs".
    public static func appendingHandoff(_ handoff: String, title: String, to text: String, now: Date = Date()) -> String {
        let body = handoff.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .prefix(2).joined(separator: " ")
        let line = "- \(stamp(now)) · \"\(title)\": " + String(body.prefix(320))
        return replacing(.recent, with: lines(of: .recent, in: text) + [line], in: text)
    }

    /// Automate's handoff when the thread didn't write one: its "→"/"✗" lines (else its first line), at most two.
    public static func fallbackHandoff(answer: String, failed: Bool) -> String {
        if failed { return "✗ didn't finish: " + String(answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }
        let lines = Captures.outcome(fromReply: answer)
        return lines.prefix(2).joined(separator: " ")
    }

    // MARK: Folding

    /// Past the limit: the handoffs to fold (all but the newest `keepRecent`), or nil when it's short enough.
    public static func foldPlan(_ text: String, limit: Int = wordLimit) -> (old: [String], keep: [String])? {
        guard words(text) > limit else { return nil }
        let recent = lines(of: .recent, in: text)
        guard recent.count > keepRecent / 2 else { return nil }
        let keep = max(keepRecent / 2, min(keepRecent, recent.count - 1))
        return (Array(recent.dropLast(keep)), Array(recent.suffix(keep)))
    }

    /// The prompt for a model run that folds old handoffs into the summary.
    public static func foldPrompt(earlier: [String], old: [String]) -> String {
        """
        Fold these older entries from \(UserName.name)'s calendar-chat memory into a short summary (at most 180 words, \
        markdown bullets "- "). Keep decisions that still matter, preferences he stated, and follow-ups that may still \
        be open (with their dates); drop what's done or routine. No preamble.

        Current summary:
        \(earlier.isEmpty ? "(none)" : earlier.joined(separator: "\n"))

        Entries to fold:
        \(old.joined(separator: "\n"))

        Reply with ONLY the new summary bullets.
        """
    }

    /// The text with `old` handoffs gone and the summary replaced. Without a usable model summary: each old handoff is
    /// cut to its date and title (and the summary's oldest lines dropped while it's still too long).
    public static func folded(_ text: String, old: [String], keep: [String], summary: String?, limit: Int = wordLimit) -> String {
        var earlier: [String]
        if let s = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, words(s) <= 260 {
            earlier = s.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { $0.hasPrefix("- ") ? $0 : "- " + $0.trimmingCharacters(in: CharacterSet(charactersIn: "-* ")) }
        } else {
            earlier = lines(of: .earlier, in: text) + old.map { line in
                // "- 2026-11-19 15:30 · "Title": …" → "- 2026-11-19: Title"
                let date = line.dropFirst(2).prefix(10)
                let title = line.range(of: "\"").flatMap { r in line[r.upperBound...].range(of: "\"").map { line[r.upperBound..<$0.lowerBound] } }
                return "- \(date): \(title ?? line.dropFirst(2).prefix(60))"
            }
        }
        var out = replacing(.recent, with: keep, in: text)
        out = replacing(.earlier, with: earlier, in: out)
        while words(out) > limit, earlier.count > 1 {
            earlier.removeFirst()
            out = replacing(.earlier, with: earlier, in: out)
        }
        return out
    }

    // MARK: Threads

    /// A thread title from the message: its first line, cut at a word near 60 characters.
    public static func title(from message: String) -> String {
        let first = message.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard first.count > 60 else { return first.isEmpty ? "Calendar" : first }
        let cut = first.prefix(60)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return String(word) + "…"
    }

    /// A text that should start a new calendar thread: "cal …", "cal: …", "calendar: …". Returns the rest.
    public static func phoneMessage(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["calendar:", "cal:", "cal "] where t.lowercased().hasPrefix(p) {
            let rest = t.dropFirst(p.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    /// A calendar thread's instructions: the Inbox's (calendar, tracks, reminders, notes, work handed to threads), its
    /// own scope, and the shared memory with how to keep it.
    public static func systemPrompt(_ c: Captures.Context, memoryFile: URL, memory: String, prioritiesFile: URL) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE yyyy-MM-dd HH:mm zzz"
        let intro = """
        You are one Calendar thread: \(UserName.Name) started this thread for one request from Automate's Calendar tab (each \
        request gets its own thread; follow-ups he sends here continue it). Now: \(f.string(from: c.now)). Handle it \
        fully without asking unless it's truly ambiguous (then do the safe part and ask one short question). Work you \
        hand to other threads reports back here.
        """
        return Captures.systemPrompt(c, intro: intro) + """


        Shared calendar-chat memory (\(memoryFile.path); every Calendar thread reads it):
        <calendar-memory>
        \(memory.trimmingCharacters(in: .whitespacesAndNewlines))
        </calendar-memory>
        Keep it current by editing that file in place: a preference he states that should hold from now on goes under \
        "\(Section.standing.rawValue)" (dated); something waiting on a later step under "\(Section.followUps.rawValue)" \
        (remove it when done); before your final reply, append ONE line to "\(Section.recent.rawValue)": \
        `- YYYY-MM-DD HH:MM · "<this thread's title>": <what was decided or done, and what's next, 1-2 short lines>`. \
        Priorities ("focus garden this week") go in \(prioritiesFile.path), not in the memory. Don't rewrite or reorder \
        other entries; Automate folds old ones into the summary.
        """
    }
}

extension Store {
    public var calendarChatDir: URL { root.appendingPathComponent("calendar-chat", isDirectory: true) }
    public var calendarMemoryFile: URL { calendarChatDir.appendingPathComponent("memory.md") }

    /// The shared memory, made from the template the first time.
    public func loadCalendarMemory() -> String {
        if let s = try? String(contentsOf: calendarMemoryFile, encoding: .utf8) { return s }
        try? FileManager.default.createDirectory(at: calendarChatDir, withIntermediateDirectories: true)
        let t = CalendarChat.template(priorities: prioritiesFile)
        try? t.write(to: calendarMemoryFile, atomically: true, encoding: .utf8)
        return t
    }

    /// The memory file's URL, made from the template first if missing.
    public func loadCalendarMemoryURL() -> URL {
        _ = loadCalendarMemory()
        return calendarMemoryFile
    }

    public func saveCalendarMemory(_ s: String) {
        try? FileManager.default.createDirectory(at: calendarChatDir, withIntermediateDirectories: true)
        try? s.write(to: calendarMemoryFile, atomically: true, encoding: .utf8)
    }
}
