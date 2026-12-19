import Foundation

/// Calendar changes Claude makes in ordinary threads and loops (Google Calendar MCP `create_event` / `update_event` /
/// `delete_event`), applied straight to the cached calendar so Today shows them within seconds instead of after the
/// next 3-hourly read. Results that can't be applied directly (unreadable, recurring) ask for one full read instead.
public enum CalendarWrites {
    public enum Tool: String, Sendable { case create, update, delete }

    /// What one successful write tool result means for the cache.
    public enum Change: Equatable, Sendable {
        /// The event as it is now (created or updated).
        case upsert(CalendarEvent)
        /// This event (and, for a recurring series, its instances) is gone.
        case delete(id: String)
        /// The cache can't be fixed from the result alone: read the calendar again.
        case needsRead
    }

    /// The write tool this is (`mcp__claude_ai_Google_Calendar__create_event` etc.), or nil for any other tool.
    public static func tool(named name: String) -> Tool? {
        guard name.hasPrefix("mcp__"), name.contains("Google_Calendar__") else { return nil }
        if name.hasSuffix("__create_event") { return .create }
        if name.hasSuffix("__update_event") { return .update }
        if name.hasSuffix("__delete_event") { return .delete }
        return nil
    }

    /// The Google JSON in a tool result: the text itself, or the file the CLI saved a big result to.
    static func json(_ text: String) -> [String: Any]? {
        if let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { return o }
        guard let r = text.range(of: #"saved to (/[^\s]+)"#, options: .regularExpression) else { return nil }
        let path = String(text[r].dropFirst("saved to ".count)).trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Read one successful write result. Create/update return the whole event; delete returns {"id", "status":
    /// "cancelled"} (seen live, 2026-11-18). `inputEventId` is the tool call's `eventId`, used if a delete's result
    /// carries no id. A recurring series (`recurrence` set) can't be expanded here, so it needs a read.
    public static func change(tool: Tool, result: String, inputEventId: String? = nil,
                              calendar: Calendar = .current) -> Change {
        let o = json(result)
        switch tool {
        case .delete:
            if let id = (o?["id"] as? String) ?? inputEventId, !id.isEmpty { return .delete(id: id) }
            return .needsRead
        case .create, .update:
            guard let o else { return .needsRead }
            if o["recurrence"] != nil { return .needsRead }
            if (o["status"] as? String) == "cancelled", let id = o["id"] as? String { return .delete(id: id) }
            guard let e = Scheduler.parseGoogleEvent(o, calendar: calendar) else { return .needsRead }
            return .upsert(e)
        }
    }

    /// Follows a session's events and turns each successful calendar write result into a `Change`.
    public struct Watcher: Sendable {
        var pending: [String: Tool] = [:]
        public init() {}

        public mutating func observe(_ event: ClaudeEvent) -> Change? {
            switch event {
            case let .toolUse(id, name, _, _):
                if let t = CalendarWrites.tool(named: name) { pending[id] = t }
                return nil
            case let .toolResult(id, text, isError):
                guard let t = pending.removeValue(forKey: id), !isError else { return nil }
                return CalendarWrites.change(tool: t, result: text)
            default:
                return nil
            }
        }
    }
}

extension CalendarSnapshot {
    /// Apply one change to the cache. An event outside the range that was read is left out (and removed if it was
    /// in, e.g. moved out). Returns false when nothing changed. `.needsRead` is never applied here.
    @discardableResult
    public mutating func apply(_ change: CalendarWrites.Change) -> Bool {
        switch change {
        case let .upsert(e):
            let before = events
            events.removeAll { $0.id == e.id }
            if e.end > from && e.start < to {
                events.append(e)
                events.sort { $0.start < $1.start }
            }
            return events != before
        case let .delete(id):
            // Instances of a recurring series are "<series id>_<start>".
            let n = events.count
            events.removeAll { $0.id == id || $0.id.hasPrefix(id + "_") }
            return events.count != n
        case .needsRead:
            return false
        }
    }
}
