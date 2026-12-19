import XCTest
@testable import AutomateCore

final class OutcomeProgressTests: XCTestCase {
    func t(_ id: String, owner: String = "me", done: Bool = false) -> TrackNode { .task(id, id.capitalized, owner: owner, done: done) }

    /// The garden bug: "Fellowship or grant won" (any) was met by a done Claude research step.
    func testPrepAloneDoesNotWinAnOutcome() {
        var won = TrackNode.goal("fellowship", "Fellowship or grant won", rule: .any, [
            t("research-student-programs", owner: "claude", done: true), t("decide-incorporate"), t("apply-two-programs")])
        XCTAssertTrue(Tracks.isOutcome(won))
        XCTAssertEqual(Tracks.progress(won), Tracks.preparedCap)
        XCTAssertTrue(Tracks.isPrepared(won))
        XCTAssertFalse(Tracks.isComplete(won))
        let funded = TrackNode.goal("funded", "Funded to work on garden full time", rule: .any, [won, t("revenue")])
        XCTAssertEqual(Tracks.progress(funded), Tracks.preparedCap, "the cap carries up")
        XCTAssertFalse(Tracks.isComplete(funded))
        // One of his steps done: normal math again.
        won.children[1].done = true
        XCTAssertEqual(Tracks.progress(won), 1)
        XCTAssertFalse(Tracks.isPrepared(won))
    }

    func testOnlyOutcomeGoalsAreCapped() {
        let prep = TrackNode.goal("sheet", "Review sheet ready", rule: .all, [t("a", owner: "claude", done: true), t("b", owner: "draft", done: true)])
        XCTAssertFalse(Tracks.isOutcome(prep))
        XCTAssertEqual(Tracks.progress(prep), 1)
        // Mixed under all: his part done counts.
        let mixed = TrackNode.goal("offer", "Offer accepted", rule: .all, [t("a", owner: "claude", done: true), t("b", done: true)])
        XCTAssertEqual(Tracks.progress(mixed), 1)
        // Partial prep below the cap is unchanged.
        let partial = TrackNode.goal("paid", "First customer paid", rule: .all, [t("a", owner: "claude", done: true), t("b"), t("c"), t("d")])
        XCTAssertEqual(Tracks.progress(partial), 0.25)
        // outcome:false switches the guess off; outcome:true or evidence switches it on.
        var off = TrackNode.goal("w", "Won", rule: .any, [t("a", owner: "claude", done: true), t("b")])
        off.outcome = false
        XCTAssertEqual(Tracks.progress(off), 1)
        var ev = TrackNode.goal("pr", "PR 27 in", rule: .all, [t("a", owner: "claude", done: true)])
        ev.evidence = EvidenceRule(.object([("type", .string("git")), ("repo", .string("~/x")), ("tag", .string("v1"))]))
        XCTAssertNotNil(ev.evidence)
        XCTAssertTrue(Tracks.isPrepared(ev))
        ev.done = true
        XCTAssertEqual(Tracks.progress(ev), 1, "verified by evidence (or checked by hand) wins")
        // A goal under it checked off by hand counts as his.
        var sub = TrackNode.goal("s", "Sub", rule: .all, [t("x", owner: "claude")])
        sub.done = true
        XCTAssertEqual(Tracks.progress(.goal("h", "Hired", rule: .any, [sub, t("y")])), 1)
        XCTAssertFalse(Tracks.isOutcome(t("won")), "tasks are never outcome goals")
        XCTAssertTrue(Tracks.isOutcome(.goal("x", "Grant awarded", [])))
        XCTAssertFalse(Tracks.isOutcome(.goal("x", "Windows build", [])), "whole words only")
    }

    func lint(_ json: String) -> TrackLint.Report { TrackLint.lint(text: json, creating: false)[0] }
    static func track(_ kids: String) -> String {
        #"{"id":"e","kind":"goal","title":"E","rule":"all","group":"active","vision":"v","standing":"s","children":["# + kids
            + #",{"id":"z","kind":"task","title":"Z","owner":"me","done":false}]}"#
    }

    func testLintFlagsStepsUnderAny() {
        let r = lint(Self.track(#"{"id":"f","kind":"goal","title":"Fellowship or grant won","rule":"any","children":[{"id":"research","kind":"task","title":"Research student programs","owner":"claude","prompt":"p","done":true},{"id":"decide","kind":"task","title":"Decide whether to incorporate","owner":"me","done":false},{"id":"apply","kind":"task","title":"Apply to two programs","owner":"me","done":false,"after":["f/decide"]}]}"#))
        XCTAssertTrue(r.errors.isEmpty, "\(r.errors)")
        let w = r.warnings.first { $0.contains("alternative routes") } ?? ""
        XCTAssertTrue(w.hasPrefix("e › f:"), w)
        XCTAssertTrue(w.contains("research is Claude's") && w.contains("decide is a prep step") && w.contains("apply comes after decide"), w)
        XCTAssertFalse(r.warnings.contains { $0.contains("outcome goal") }, "it has me tasks")

        // Real alternatives: routes as goals, or tasks that each finish it. No warning.
        let ok = lint(Self.track(#"{"id":"g","kind":"goal","title":"Launch channel lands","rule":"any","children":[{"id":"hn","kind":"goal","title":"Show HN","rule":"all","children":[{"id":"a","kind":"task","title":"Research titles","owner":"claude","prompt":"p","done":false},{"id":"b","kind":"task","title":"Post Show HN","owner":"me","done":false}]},{"id":"ph","kind":"task","title":"Get featured on Product Hunt","owner":"me","done":false}]}"#))
        XCTAssertFalse(ok.warnings.contains { $0.contains("alternative routes") }, "\(ok.warnings)")
        XCTAssertTrue(TrackLint.isPrepTitle("Look up deadlines") && !TrackLint.isPrepTitle("Look good") && !TrackLint.isPrepTitle("Listen"))
    }

    func testLintFlagsOutcomeWithOnlyClaudePrep() {
        let r = lint(Self.track(#"{"id":"o","kind":"goal","title":"Paper accepted","rule":"all","children":[{"id":"a","kind":"task","title":"Write related work","owner":"claude","prompt":"p","done":false},{"id":"b","kind":"task","title":"Format for the venue","owner":"draft","prompt":"p","done":false}]}"#))
        XCTAssertTrue(r.warnings.contains { $0.hasPrefix("e › o: an outcome goal") }, "\(r.warnings)")
        let withEvidence = lint(Self.track(#"{"id":"o","kind":"goal","title":"Paper accepted","rule":"all","evidence":{"type":"email","query":"accepted"},"children":[{"id":"a","kind":"task","title":"Write related work","owner":"claude","prompt":"p","done":false},{"id":"b","kind":"task","title":"Format it","owner":"claude","prompt":"p","done":false}]}"#))
        XCTAssertFalse(withEvidence.warnings.contains { $0.contains("outcome goal") }, "\(withEvidence.warnings)")
        XCTAssertTrue(lint(Self.track(#"{"id":"o","kind":"goal","title":"X","rule":"all","outcome":"yes","children":[{"id":"a","kind":"task","title":"A","owner":"me","done":false},{"id":"b","kind":"task","title":"B","owner":"me","done":false}]}"#)).errors.contains { $0.contains("outcome") })
    }

    /// Read-only: `PREP_LIVE=<copy of tracks.json> swift test --filter testLiveScan` lists what the new rules flag.
    func testLiveScan() throws {
        guard let path = ProcessInfo.processInfo.environment["PREP_LIVE"] else { throw XCTSkip("set PREP_LIVE") }
        let file = try Tracks.load(URL(fileURLWithPath: path))
        for t in file.tracks where t.version == 2 {
            func walk(_ n: TrackNode, _ p: [String]) {
                if !n.isTask {
                    let raw = Tracks.ruleProgress(n), now = Tracks.progress(n)
                    if Tracks.isOutcome(n) {
                        print("OUTCOME \(([t.id] + p).joined(separator: "/")) · \(n.title) · \(Int(raw * 100))% → \(Int(now * 100))%"
                              + (Tracks.isPrepared(n) ? " PREPARED" : "") + (abs(raw - now) > 1e-9 ? " CHANGED" : ""))
                    } else if abs(raw - now) > 1e-9 {
                        print("CHANGED \(([t.id] + p).joined(separator: "/")) · \(n.title) · \(Int(raw * 100))% → \(Int(now * 100))%")
                    }
                }
                for c in n.children { walk(c, p + [c.id]) }
            }
            print("TRACK \(t.id) \(Int(Tracks.ruleProgress(t.root) * 100))% → \(Int(Tracks.progress(t) * 100))%")
            walk(t.root, [])
        }
    }
}
