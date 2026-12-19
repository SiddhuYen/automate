import XCTest
@testable import AutomateCore

final class CalendarChatTests: XCTestCase {
    let pri = URL(fileURLWithPath: "/d/tracks/priorities.md")

    func testTemplateSectionsAndHandoff() {
        let t = CalendarChat.template(priorities: pri)
        XCTAssertTrue(t.contains("/d/tracks/priorities.md"), "links the priorities file instead of copying it")
        XCTAssertTrue(CalendarChat.lines(of: .standing, in: t).contains { $0.contains("midnight") })
        XCTAssertTrue(CalendarChat.lines(of: .recent, in: t).isEmpty)
        let now = DateComponents(calendar: .current, year: 2026, month: 11, day: 19, hour: 15, minute: 30).date!
        var m = CalendarChat.appendingHandoff("Moved PS9 to Sunday 2–5.\nNext: approve it.\nignored third line", title: "Move PS9", to: t, now: now)
        m = CalendarChat.appendingHandoff("Applications on hold until Dec 5.", title: "Hold apps", to: m, now: now)
        let recent = CalendarChat.lines(of: .recent, in: m)
        XCTAssertEqual(recent, ["- 2026-11-19 15:30 · \"Move PS9\": Moved PS9 to Sunday 2–5. Next: approve it.",
                                "- 2026-11-19 15:30 · \"Hold apps\": Applications on hold until Dec 5."])
        XCTAssertEqual(CalendarChat.lines(of: .standing, in: m), CalendarChat.lines(of: .standing, in: t), "other sections untouched")
        XCTAssertTrue(m.hasSuffix("## Earlier (summary)\n"), m)
    }

    func testFallbackHandoff() {
        XCTAssertEqual(CalendarChat.fallbackHandoff(answer: "Sure.\n→ calendar: PS9 Sun 2–5\n→ tracks: added X\n→ reminder: Y", failed: false),
                       "→ calendar: PS9 Sun 2–5 → tracks: added X")
        XCTAssertTrue(CalendarChat.fallbackHandoff(answer: "boom", failed: true).hasPrefix("✗ didn't finish"))
    }

    func testFoldKeepsNewestAndStaysUnderLimit() {
        var m = CalendarChat.template(priorities: pri)
        let long = Array(repeating: "word", count: 90).joined(separator: " ")
        for i in 0..<30 { m = CalendarChat.appendingHandoff("entry \(i) " + long, title: "T\(i)", to: m) }
        XCTAssertGreaterThan(CalendarChat.words(m), CalendarChat.wordLimit)
        let plan = CalendarChat.foldPlan(m)!
        XCTAssertEqual(plan.keep.count, CalendarChat.keepRecent)
        XCTAssertTrue(plan.keep.last!.contains("entry 29"))
        // With a model summary.
        let a = CalendarChat.folded(m, old: plan.old, keep: plan.keep, summary: "- Nov: moved PS9; apps on hold\n* Spanish final prep set")
        XCTAssertEqual(CalendarChat.lines(of: .earlier, in: a), ["- Nov: moved PS9; apps on hold", "- Spanish final prep set"])
        XCTAssertEqual(CalendarChat.lines(of: .recent, in: a).count, CalendarChat.keepRecent)
        XCTAssertLessThanOrEqual(CalendarChat.words(a), CalendarChat.wordLimit)
        XCTAssertNil(CalendarChat.foldPlan(a), "short enough after folding")
        // Without one: a plain cut to date + title.
        let b = CalendarChat.folded(m, old: plan.old, keep: plan.keep, summary: nil)
        XCTAssertTrue(CalendarChat.lines(of: .earlier, in: b).first!.hasSuffix(": T0"), CalendarChat.lines(of: .earlier, in: b).first!)
        XCTAssertLessThanOrEqual(CalendarChat.words(b), CalendarChat.wordLimit)
        XCTAssertTrue(b.contains("## Standing preferences") && b.contains("midnight"), "standing preferences are never folded")
    }

    func testTitlesAndPhonePrefix() {
        XCTAssertEqual(CalendarChat.title(from: "move PS9 to sunday\nmore"), "move PS9 to sunday")
        let t = CalendarChat.title(from: String(repeating: "plan the spanish final prep week ", count: 4))
        XCTAssertTrue(t.hasSuffix("…") && t.count <= 61, t)
        XCTAssertEqual(CalendarChat.phoneMessage("Cal: move gym to 6"), "move gym to 6")
        XCTAssertEqual(CalendarChat.phoneMessage("cal move gym to 6"), "move gym to 6")
        XCTAssertEqual(CalendarChat.phoneMessage("calendar: what's tomorrow"), "what's tomorrow")
        XCTAssertNil(CalendarChat.phoneMessage("calculus pset due friday"))
        XCTAssertNil(CalendarChat.phoneMessage("cal:"))
    }

    func testPromptHasMemoryInboxActionsAndPriorityLink() {
        let c = Captures.Context(tracksFile: URL(fileURLWithPath: "/d/tracks/tracks.json"), notesDir: URL(fileURLWithPath: "/d/tracks/notes"),
                                 stagingDir: URL(fileURLWithPath: "/d/tracks/staging"), app: "/A", memoryFiles: [], calendarMode: .suggest)
        let p = CalendarChat.systemPrompt(c, memoryFile: URL(fileURLWithPath: "/d/calendar-chat/memory.md"),
                                          memory: "# m\n- apps on hold", prioritiesFile: pri)
        XCTAssertTrue(p.contains("You are one Calendar thread") && !p.contains("You are the Automate Inbox"))
        XCTAssertTrue(p.contains("<calendar-memory>\n# m\n- apps on hold\n</calendar-memory>"))
        XCTAssertTrue(p.contains("Google Calendar") && p.contains("/d/tracks/tracks.json") && p.contains("never the whole series"))
        XCTAssertTrue(p.contains("Priorities (\"focus garden this week\") go in /d/tracks/priorities.md"))
        XCTAssertTrue(Captures.systemPrompt(c).contains("You are the Automate Inbox"), "the Inbox prompt is unchanged")
    }
}
