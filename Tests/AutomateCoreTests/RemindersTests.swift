import XCTest
@testable import AutomateCore

final class RemindersTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now: Date = cal.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 15, minute: 0))!
    let thread = UUID()

    func parse(_ text: String, name: String = "x") -> Result<Reminders.Request, Reminders.ParseError> {
        Reminders.parse(text, name: name, created: now, calendar: cal)
    }

    func reminder(_ text: String) -> Reminder? {
        if case let .success(.set(r)) = parse(text) { return r }
        return nil
    }

    func testDurations() {
        XCTAssertEqual(Reminders.duration("45m"), 45 * 60)
        XCTAssertEqual(Reminders.duration("3h"), 3 * 3600)
        XCTAssertEqual(Reminders.duration("1h30m"), 5400)
        XCTAssertEqual(Reminders.duration("in 3 hours"), 3 * 3600)
        XCTAssertEqual(Reminders.duration("1.5h"), 5400)
        XCTAssertEqual(Reminders.duration("2d"), 2 * 86400)
        XCTAssertEqual(Reminders.duration("90"), 90 * 60)
        XCTAssertEqual(Reminders.duration("90 min"), 90 * 60)
        XCTAssertNil(Reminders.duration("soon"))
        XCTAssertNil(Reminders.duration("3 fortnights"))
        XCTAssertNil(Reminders.duration("0m"))
        XCTAssertNil(Reminders.duration(""))
    }

    func testRelativeReminder() throws {
        let r = try XCTUnwrap(reminder("---\nin: 3h\nthread: \(thread.uuidString)\n---\nBack to the tests.\n"))
        XCTAssertEqual(r.due, now.addingTimeInterval(3 * 3600))
        XCTAssertEqual(r.threadId, thread)
        XCTAssertEqual(r.text, "Back to the tests.")
        XCTAssertNil(r.sentAt)
    }

    func testClockTimes() throws {
        let full = try XCTUnwrap(reminder("---\nat: 2026-11-15 09:30\n---\nCall."))
        XCTAssertEqual(full.due, cal.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 9, minute: 30)))
        // Later today, and a time that already passed today = tomorrow.
        let later = try XCTUnwrap(reminder("---\nat: 17:30\n---\nGo."))
        XCTAssertEqual(later.due, cal.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 17, minute: 30)))
        let passed = try XCTUnwrap(reminder("---\nat: 9:00\n---\nGo."))
        XCTAssertEqual(passed.due, cal.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 9, minute: 0)))
    }

    func testBadFiles() {
        guard case .failure = parse("---\nin: 3h\n---\n  \n") else { return XCTFail("no text") }
        guard case .failure = parse("---\nthread: x\n---\nHi") else { return XCTFail("no time") }
        guard case .failure = parse("---\nin: later\n---\nHi") else { return XCTFail("bad in") }
        guard case .failure = parse("---\nat: 25:00\n---\nHi") else { return XCTFail("bad at") }
    }

    func testSameNameMovesAndCancelCancels() throws {
        var list: [Reminder] = []
        guard case let .success(first) = parse("---\nin: 1h\nthread: \(thread.uuidString)\n---\nA", name: "tests"),
              case let .success(moved) = parse("---\nin: 2h\nthread: \(thread.uuidString)\n---\nA", name: "tests"),
              case let .success(other) = parse("---\nin: 30m\n---\nB", name: "tests"),
              case let .success(cancel) = parse("---\ncancel: true\nthread: \(thread.uuidString)\n---\n", name: "tests")
        else { return XCTFail() }
        Reminders.apply(first, to: &list)
        Reminders.apply(moved, to: &list)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].due, now.addingTimeInterval(7200))
        Reminders.apply(other, to: &list) // same name, no thread: a different reminder
        XCTAssertEqual(list.map(\.text), ["B", "A"]) // sorted by due
        Reminders.apply(cancel, to: &list)
        XCTAssertEqual(list.map(\.text), ["B"])
    }

    func testSentOnesAreNotReplaced() throws {
        guard case let .success(.set(r)) = parse("---\nin: 1h\n---\nA", name: "n"),
              case let .success(again) = parse("---\nin: 2h\n---\nA again", name: "n") else { return XCTFail() }
        var sent = r
        sent.sentAt = now
        var list = [sent]
        Reminders.apply(again, to: &list)
        XCTAssertEqual(list.count, 2)
    }

    func testPhoneText() {
        let r = Reminder(name: "x", text: "Finish it.", due: now, threadId: nil)
        XCTAssertEqual(Reminders.phoneText(r, now: now.addingTimeInterval(30)), "URGENT: Finish it.")
        XCTAssertTrue(Reminders.phoneText(r, now: now.addingTimeInterval(3600)).hasPrefix("URGENT: Finish it. (was due "))
    }

    func testPromptCarriesThreadAndFolder() {
        let p = Reminders.threadPrompt(dir: URL(fileURLWithPath: "/tmp/rem"), threadId: thread)
        XCTAssertTrue(p.contains("/tmp/rem/"))
        XCTAssertTrue(p.contains(thread.uuidString))
        XCTAssertTrue(p.contains("URGENT"))
    }
}
