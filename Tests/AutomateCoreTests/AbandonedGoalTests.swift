import XCTest
@testable import AutomateCore

/// Dropping a path's outcome kills the path; it must not finish it (the Initech bug, 2026-11-24).
final class AbandonedGoalTests: XCTestCase {
    private func task(_ id: String, _ title: String, done: Bool = false, dropped: Bool = false) -> TrackNode {
        var t = TrackNode.task(id, title, done: done)
        if dropped { t.status = .dropped }
        return t
    }

    private func initech(dropOffer: Bool) -> TrackNode {
        .goal("pt-initech", "Initech", rule: .all, [
            task("chat", "First chat", done: true),
            task("thanks", "Send the thank-you email", done: true),
            task("next", "Do Initech's next step", dropped: true),
            task("offer", "Get the Initech offer and accept it", dropped: dropOffer),
        ])
    }

    func testDroppingTheOfferKillsThePathInsteadOfFinishingIt() {
        let job = TrackNode.goal("parttime", "Paid part-time role", rule: .any, [
            initech(dropOffer: true),
            .goal("pt-lane", "Lane", rule: .all, [task("email", "Email Chris", done: true), task("call", "Call Pat")]),
        ])
        let n = job.children[0]
        XCTAssertTrue(n.isAbandoned)
        XCTAssertTrue(n.isDropped)
        XCTAssertFalse(Tracks.isComplete(n))
        XCTAssertFalse(Tracks.isComplete(job), "a dead path can't win an `any` goal")
        XCTAssertEqual(Tracks.progress(job), 0.5, accuracy: 1e-9, "the job goal follows Lane (1 of 2)")
    }

    func testDroppingAnOrdinaryStepStillJustSkipsIt() {
        let n = initech(dropOffer: false)
        XCTAssertFalse(n.isAbandoned)
        XCTAssertEqual(Tracks.progress(n), 2.0 / 3, accuracy: 1e-9)
        var skipLast = n
        skipLast.children[3].done = true
        XCTAssertTrue(Tracks.isComplete(skipLast), "skipping 'next step' and getting the offer = done")
    }

    func testLostOutcomeWithOpenWorkStaysInPlayButCantFinish() {
        var g = TrackNode.goal("traction", "People use it", rule: .all, [
            .goal("ready", "First run works", rule: .all, [task("a", "Ship it", done: true), task("b", "Publish 0.9.4")]),
            .goal("launch", "Plugin launched on Show HN", rule: .all, [task("c", "Post Show HN")]),
        ])
        g.children[1].status = .dropped
        XCTAssertFalse(g.isAbandoned, "open work under it must stay visible")
        XCTAssertEqual(Tracks.progress(g), 0.25, accuracy: 1e-9, "the dropped launch counts as 0")
        g.children[0].children[1].done = true
        XCTAssertFalse(Tracks.isComplete(g))
        XCTAssertTrue(g.isAbandoned, "nothing open left and its outcome was dropped")
    }

    func testEveryPartDroppedIsDropped() {
        let g = TrackNode.goal("g", "Some goal", rule: .any, [task("a", "A", dropped: true), task("b", "B", dropped: true)])
        XCTAssertTrue(g.isDropped)
    }

    func testOutcomeOverrideAndManualDone() {
        var n = initech(dropOffer: true)
        n.children[3].outcome = false
        XCTAssertFalse(n.isAbandoned, "outcome: false makes it an ordinary step")
        var m = initech(dropOffer: true)
        m.done = true
        XCTAssertFalse(m.isAbandoned)
        XCTAssertTrue(Tracks.isComplete(m))
    }
}

extension AbandonedGoalTests {
    /// Read-only: `ABANDON_LIVE=<copy of tracks.json> swift test --filter testLiveAbandoned` lists dead paths + track %.
    func testLiveAbandoned() throws {
        guard let path = ProcessInfo.processInfo.environment["ABANDON_LIVE"] else { throw XCTSkip("set ABANDON_LIVE") }
        let file = try Tracks.load(URL(fileURLWithPath: path))
        for t in file.tracks {
            func walk(_ n: TrackNode, _ p: [String]) {
                if n.isAbandoned { print("ABANDONED \(([t.id] + p).joined(separator: "/")) · \(n.title)") }
                if !n.isTask, p.count <= 1 { print("GOAL \(([t.id] + p).joined(separator: "/")) \(Int(Tracks.progress(n) * 100))% complete=\(Tracks.isComplete(n))") }
                for c in n.children { walk(c, p + [c.id]) }
            }
            walk(t.root, [])
        }
    }
}
