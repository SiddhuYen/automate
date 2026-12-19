import XCTest
@testable import AutomateCore

final class CalendarWritesTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }

    /// Read on Nov 18 at 13:52, covering Nov 18 – Dec 2.
    func snapshot() -> CalendarSnapshot {
        CalendarSnapshot(events: [CalendarEvent(id: "cls", title: "Class", start: at(18, 10), end: at(18, 12)),
                                  CalendarEvent(id: "lab", title: "Lab", start: at(19, 14), end: at(19, 17)),
                                  CalendarEvent(id: "wk_20261120T180000Z", title: "Weekly", start: at(20, 10), end: at(20, 11)),
                                  CalendarEvent(id: "wk_20261127T180000Z", title: "Weekly", start: at(27, 10), end: at(27, 11))],
                         fetchedAt: at(18, 13, 52), from: at(18, 0), to: at(18, 0).addingTimeInterval(14 * 86400))
    }

    /// The create_event result the Inbox thread got for "Spring Show" (2026-11-18, trimmed).
    let showEvent = #"{"availability":"AVAILABILITY_BUSY","conferenceData":{},"created":"2026-11-18T22:13:33Z","description":"End time is a guess.","end":{"dateTime":"2026-11-19T03:45:00Z","timeZone":"America/Los_Angeles"},"eventType":"DEFAULT","id":"abc123eventid","start":{"dateTime":"2026-11-19T01:45:00Z","timeZone":"America/Los_Angeles"},"status":"confirmed","summary":"Spring Show","updated":"2026-11-18T22:13:33Z"}"#

    func testToolNames() {
        XCTAssertEqual(CalendarWrites.tool(named: "mcp__claude_ai_Google_Calendar__create_event"), .create)
        XCTAssertEqual(CalendarWrites.tool(named: "mcp__claude_ai_Google_Calendar__update_event"), .update)
        XCTAssertEqual(CalendarWrites.tool(named: "mcp__claude_ai_Google_Calendar__delete_event"), .delete)
        XCTAssertNil(CalendarWrites.tool(named: "mcp__claude_ai_Google_Calendar__list_events"))
        XCTAssertNil(CalendarWrites.tool(named: "mcp__claude_ai_Microsoft_365__outlook_create_event"))
        XCTAssertNil(CalendarWrites.tool(named: "Bash"))
    }

    func testCreateIsUpsertedIntoTheSnapshot() {
        let change = CalendarWrites.change(tool: .create, result: showEvent, calendar: cal)
        guard case let .upsert(e) = change else { return XCTFail("\(change)") }
        XCTAssertEqual(e.id, "abc123eventid")
        XCTAssertEqual(e.title, "Spring Show")
        XCTAssertEqual(e.start, at(18, 17, 45))
        XCTAssertEqual(e.end, at(18, 19, 45))
        var snap = snapshot()
        XCTAssertTrue(snap.apply(change))
        XCTAssertEqual(snap.events.map(\.id), ["cls", "abc123eventid", "lab", "wk_20261120T180000Z", "wk_20261127T180000Z"],
                       "inserted in start order")
        XCTAssertEqual(snap.fetchedAt, at(18, 13, 52), "a direct fix doesn't count as a fresh read")
        XCTAssertFalse(snap.apply(change), "the same result twice changes nothing")
        XCTAssertEqual(snap.events.count, 5)
    }

    func testUpdateReplacesById() {
        let moved = #"{"id":"lab","summary":"Lab (moved)","status":"confirmed","start":{"dateTime":"2026-11-19T23:00:00Z"},"end":{"dateTime":"2026-11-20T01:00:00Z"}}"#
        var snap = snapshot()
        XCTAssertTrue(snap.apply(CalendarWrites.change(tool: .update, result: moved, calendar: cal)))
        let lab = snap.events.filter { $0.id == "lab" }
        XCTAssertEqual(lab.count, 1)
        XCTAssertEqual(lab.first?.title, "Lab (moved)")
        XCTAssertEqual(lab.first?.start, at(19, 15))
        // An update to an event that wasn't cached (created before the read range filled in) is added.
        let other = #"{"id":"new1","summary":"Coffee","start":{"dateTime":"2026-11-21T10:00:00-08:00"},"end":{"dateTime":"2026-11-21T10:30:00-08:00"}}"#
        XCTAssertTrue(snap.apply(CalendarWrites.change(tool: .update, result: other, calendar: cal)))
        XCTAssertTrue(snap.events.contains { $0.id == "new1" })
    }

    func testAllDayEvent() {
        let allDay = #"{"id":"off","summary":"Family day","start":{"date":"2026-11-26"},"end":{"date":"2026-11-27"}}"#
        guard case let .upsert(e) = CalendarWrites.change(tool: .create, result: allDay, calendar: cal) else { return XCTFail() }
        XCTAssertTrue(e.allDay)
        XCTAssertEqual(e.start, at(26, 0))
    }

    func testDelete() {
        let result = #"{"id":"cls","status":"cancelled"}"#
        let change = CalendarWrites.change(tool: .delete, result: result)
        XCTAssertEqual(change, .delete(id: "cls"))
        var snap = snapshot()
        XCTAssertTrue(snap.apply(change))
        XCTAssertFalse(snap.events.contains { $0.id == "cls" })
        XCTAssertFalse(snap.apply(change), "already gone")
        // Deleting a recurring series removes its instances.
        XCTAssertTrue(snap.apply(.delete(id: "wk")))
        XCTAssertEqual(snap.events.map(\.id), ["lab"])
        // No id in the result: the call's eventId.
        XCTAssertEqual(CalendarWrites.change(tool: .delete, result: "Event deleted.", inputEventId: "lab"), .delete(id: "lab"))
        // An update that cancels it is a delete too.
        XCTAssertEqual(CalendarWrites.change(tool: .update, result: result), .delete(id: "cls"))
    }

    func testOutOfWindow() {
        var snap = snapshot()
        let later = #"{"id":"far","summary":"Winter break flight","start":{"dateTime":"2026-12-20T18:00:00Z"},"end":{"dateTime":"2026-12-20T22:00:00Z"}}"#
        XCTAssertFalse(snap.apply(CalendarWrites.change(tool: .create, result: later, calendar: cal)), "beyond the read range: left out")
        let earlier = #"{"id":"old","summary":"Yesterday","start":{"dateTime":"2026-11-17T18:00:00Z"},"end":{"dateTime":"2026-11-17T19:00:00Z"}}"#
        XCTAssertFalse(snap.apply(CalendarWrites.change(tool: .create, result: earlier, calendar: cal)))
        XCTAssertEqual(snap.events.count, 4)
        // Moved out of the range: it leaves the cache.
        let movedOut = #"{"id":"lab","summary":"Lab","start":{"dateTime":"2027-01-05T22:00:00Z"},"end":{"dateTime":"2027-01-06T01:00:00Z"}}"#
        XCTAssertTrue(snap.apply(CalendarWrites.change(tool: .update, result: movedOut, calendar: cal)))
        XCTAssertFalse(snap.events.contains { $0.id == "lab" })
        // Straddling the start of the range still counts (it's under way that day).
        let straddle = #"{"id":"late","summary":"Late night","start":{"dateTime":"2026-11-18T07:00:00Z"},"end":{"dateTime":"2026-11-18T09:00:00Z"}}"#
        XCTAssertTrue(snap.apply(CalendarWrites.change(tool: .create, result: straddle, calendar: cal)))
    }

    func testUnparseableNeedsARead() {
        XCTAssertEqual(CalendarWrites.change(tool: .create, result: "Created the event."), .needsRead)
        XCTAssertEqual(CalendarWrites.change(tool: .update, result: #"{"ok": true}"#), .needsRead, "no id or times")
        XCTAssertEqual(CalendarWrites.change(tool: .delete, result: "Done"), .needsRead)
        XCTAssertEqual(CalendarWrites.change(tool: .create, result: "Output has been saved to /nonexistent/x.json."), .needsRead)
        // A recurring series can't be expanded from the master event.
        let rec = #"{"id":"ser","summary":"garden","recurrence":["RRULE:FREQ=DAILY"],"start":{"dateTime":"2026-11-23T23:30:00Z"},"end":{"dateTime":"2026-11-24T01:00:00Z"}}"#
        XCTAssertEqual(CalendarWrites.change(tool: .create, result: rec), .needsRead)
        var snap = snapshot()
        XCTAssertFalse(snap.apply(.needsRead))
        XCTAssertEqual(snap, snapshot())
    }

    func testSpilledResultIsReadFromItsFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("calwrite-\(UUID().uuidString).json")
        try Data(showEvent.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        guard case let .upsert(e) = CalendarWrites.change(tool: .create, result: "Output has been saved to \(file.path).", calendar: cal)
        else { return XCTFail() }
        XCTAssertEqual(e.title, "Spring Show")
    }

    func testWatcherPairsResultsWithTheirToolCalls() {
        var w = CalendarWrites.Watcher()
        XCTAssertNil(w.observe(.toolUse(id: "a", name: "mcp__claude_ai_Google_Calendar__create_event", summary: "")))
        XCTAssertNil(w.observe(.toolUse(id: "b", name: "Bash", summary: "")))
        XCTAssertNil(w.observe(.toolUse(id: "c", name: "mcp__claude_ai_Google_Calendar__delete_event", summary: "")))
        XCTAssertNil(w.observe(.toolUse(id: "d", name: "mcp__claude_ai_Google_Calendar__update_event", summary: "")))
        XCTAssertNil(w.observe(.toolResult(toolUseId: "b", text: showEvent, isError: false)), "not a calendar tool")
        XCTAssertEqual(w.observe(.toolResult(toolUseId: "c", text: #"{"id":"x","status":"cancelled"}"#, isError: false)), .delete(id: "x"))
        XCTAssertNil(w.observe(.toolResult(toolUseId: "d", text: "Error: not found", isError: true)), "failed writes are ignored")
        guard case .upsert = w.observe(.toolResult(toolUseId: "a", text: showEvent, isError: false)) else { return XCTFail() }
        XCTAssertNil(w.observe(.toolResult(toolUseId: "a", text: showEvent, isError: false)), "each call counts once")
    }
}
