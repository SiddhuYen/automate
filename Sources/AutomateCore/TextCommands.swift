import Foundation

// Tracks phase 6 (BRAINSTORM-tracks-as-center.md §7): replies to the morning text and the evening check-in.

/// A line of a tracks text to number (Looks-done items carry their queue id).
public struct TextLine: Equatable, Sendable {
    public var text: String
    public var address: String
    public var looksDoneId: UUID?
    public init(text: String, address: String, looksDoneId: UUID? = nil) {
        self.text = text; self.address = address; self.looksDoneId = looksDoneId
    }
}

/// What number N meant in a text that was sent.
public struct NumberedItem: Codable, Equatable, Sendable {
    public var n: Int
    public var address: String
    public var title: String
    public var looksDoneId: UUID?
    public init(n: Int, address: String, title: String, looksDoneId: UUID?) {
        self.n = n; self.address = address; self.title = title; self.looksDoneId = looksDoneId
    }
}

/// A numbered tracks text Automate sent (kept so replies match the numbers he saw).
public struct SentTracksText: Codable, Equatable, Sendable {
    public var kind: String
    public var sentAt: Date
    public var items: [NumberedItem]
    public init(kind: String, sentAt: Date, items: [NumberedItem]) { self.kind = kind; self.sentAt = sentAt; self.items = items }
}

public enum TrackTextCommand: Equatable, Sendable {
    case done([Int])
    case yes([Int])
    case no([Int])
    /// Move item N to that day (keeping its time).
    case snooze(Int, String)
    case add(track: String, text: String)
    case plan
    case help
}

public enum TextCommands {
    /// "Reply: done 1 · y 3 / n 3 · snooze 1 thu · ? for more", with numbers from this text.
    public static func footer(_ items: [NumberedItem]) -> String {
        let task = items.first { $0.looksDoneId == nil }?.n, ask = items.first { $0.looksDoneId != nil }?.n
        var parts: [String] = []
        if let task { parts.append("done \(task)") }
        if let ask { parts.append("y \(ask) / n \(ask)") }
        parts.append("snooze \(task ?? ask ?? 1) thu")
        return "Reply: " + parts.joined(separator: " · ") + " · ? for more"
    }

    public static let help = """
    Tracks replies:
    done 2 (or done 1 3): checked off
    y 4 / n 4: yes it's done / no it isn't (Looks done?)
    snooze 2 thu: move it (tomorrow, mon…sun, 11/25)
    add career: email Sam about the internship
    plan: add this week's suggested blocks to your calendar
    Anything else goes to the Automate Inbox.
    """

    /// A tracks command, or nil (then it's for the other commands, or the Automate Inbox).
    public static func parse(_ raw: String) -> TrackTextCommand? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower == "?" { return .help }
        if lower == "plan" || lower == "/plan" { return .plan }
        if lower.hasPrefix("add "), let colon = text.firstIndex(of: ":") {
            let track = text[text.index(text.startIndex, offsetBy: 4)..<colon].trimmingCharacters(in: .whitespaces)
            let what = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !track.isEmpty, !what.isEmpty, !track.contains(" ") || track.count <= 24 { return .add(track: track, text: what) }
            return nil
        }
        let words = lower.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        guard let verb = words.first, words.count >= 2 else { return nil }
        let rest = Array(words.dropFirst())
        switch verb {
        case "done", "d", "did":
            let nums = rest.compactMap { Int($0) }
            return nums.count == rest.count && !nums.isEmpty ? .done(nums) : nil
        case "y", "yes", "yep":
            let nums = rest.compactMap { Int($0) }
            return nums.count == rest.count && !nums.isEmpty && verb == "y" ? .yes(nums) : nil
        case "n", "nope":
            let nums = rest.compactMap { Int($0) }
            return nums.count == rest.count && !nums.isEmpty && verb == "n" ? .no(nums) : nil
        case "snooze", "move":
            guard let n = Int(rest[0]) else { return nil }
            return .snooze(n, rest.count > 1 ? rest.dropFirst().joined(separator: " ") : "tomorrow")
        default:
            return nil
        }
    }

    /// "tomorrow", "thu", "thursday", "next week", "11/25", "2026-11-25" → the start of that day (after today).
    public static func day(_ s: String, now: Date = Date(), calendar cal: Calendar = .current) -> Date? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        let today = cal.startOfDay(for: now)
        if t == "tomorrow" || t == "tmrw" || t == "tmr" { return cal.date(byAdding: .day, value: 1, to: today) }
        if t == "today" { return today }
        if t == "next week" { return cal.date(byAdding: .day, value: 7, to: today) }
        let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        if let i = names.firstIndex(where: { t.hasPrefix($0) }), t.count <= 9 {
            let wd = cal.component(.weekday, from: today) - 1
            var ahead = (i - wd + 7) % 7
            if ahead == 0 { ahead = 7 }
            return cal.date(byAdding: .day, value: ahead, to: today)
        }
        if let d = Tracks.dueDate(t, calendar: cal), t.count == 10 { return cal.startOfDay(for: d) }
        let md = t.split(separator: "/").compactMap { Int($0) }
        if md.count == 2, (1...12).contains(md[0]), (1...31).contains(md[1]) {
            var c = cal.dateComponents([.year], from: today)
            c.month = md[0]; c.day = md[1]
            if let d = cal.date(from: c) { return d < today ? cal.date(byAdding: .year, value: 1, to: d) : d }
        }
        return nil
    }

    /// The new due text for "snooze": that day, keeping the old time (date-only stays date-only).
    public static func snoozedDue(_ old: String?, to day: Date, calendar cal: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd"
        let date = f.string(from: day)
        if let old, Tracks.hasTime(old), let t = old.split(separator: "T").last { return date + "T" + t.prefix(5) }
        return date
    }

    /// The item with this number in the latest text that has one (sent within the last 36 hours).
    public static func item(_ n: Int, in texts: [SentTracksText], now: Date = Date()) -> NumberedItem? {
        texts.filter { now.timeIntervalSince($0.sentAt) < 36 * 3600 }.sorted { $0.sentAt > $1.sentAt }
            .first { t in t.items.contains { $0.n == n } }?.items.first { $0.n == n }
    }

    /// Evening check-in: on these weekdays (1 = Sunday … 7 = Saturday) at this minute, once a day, until 2 hours later.
    public static func eveningIsDue(now: Date, minute: Int, weekdays: Set<Int>, lastSent: Date?, calendar cal: Calendar = .current) -> Bool {
        guard weekdays.contains(cal.component(.weekday, from: now)) else { return false }
        let today = cal.startOfDay(for: now)
        if let lastSent, lastSent >= today { return false }
        let at = today.addingTimeInterval(TimeInterval(minute * 60))
        return now >= at && now < at.addingTimeInterval(2 * 3600)
    }
}
