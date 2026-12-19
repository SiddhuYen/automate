import XCTest
@testable import AutomateCore

final class TrackTreeLayoutTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!

    func layout(_ t: Track, under path: [String] = [], in all: [Track] = [], includeDone: Bool = false,
                collapsed: Set<[String]> = []) -> TrackTreeLayout.Layout {
        TrackTreeLayout.layout(t, under: path, in: all, includeDone: includeDone, collapsed: collapsed, now: now, calendar: cal)
    }

    func task(_ id: String, due: String? = nil, done: Bool = false, after: [String] = []) -> TrackNode {
        var n = TrackNode.task(id, id, due: due, done: done)
        n.after = after
        return n
    }

    /// Children of `parent` in layout order (top to bottom).
    func kids(_ l: TrackTreeLayout.Layout, _ parent: [String]) -> [String] {
        l.nodes.filter { $0.parentPath == parent }.sorted { $0.row < $1.row }.map { $0.path.last! }
    }

    func testSiblingsByDateUndatedLastAndGoalsByEarliestOpenDescendant() {
        let t = Track(name: "T", root: .goal("t", "T", [
            task("late", due: "2026-12-20"),
            task("undated"),
            .goal("g", "Goal", due: "2026-12-30", [task("g-done", due: "2026-12-02", done: true), task("g-open", due: "2026-12-05")]),
            task("early", due: "2026-12-03"),
            task("timed", due: "2026-12-03T10:00"),
        ]))
        let l = layout(t)
        XCTAssertEqual(kids(l, []), ["timed", "early", "g", "late", "undated"],
                       "the goal sorts by its earliest open part (Dec 5), not its own due or its done part")
        XCTAssertEqual(l.node(["g"])?.dateText, "2026-12-05")
        XCTAssertEqual(l.node(["g"])?.column, 1)
        XCTAssertEqual(l.node(["g", "g-open"])?.column, 2)
        XCTAssertNil(l.node(["g", "g-done"]), "done is hidden by default")
        XCTAssertNotNil(layout(t, includeDone: true).node(["g", "g-done"]))
        // Rows only go down as you read down a column.
        let col1 = l.nodes.filter { $0.column == 1 }.sorted { $0.row < $1.row }.compactMap(\.date)
        XCTAssertEqual(col1, col1.sorted())
        XCTAssertEqual(l.rows, 5)
        XCTAssertEqual(l.columns, 3)
    }

    func testDependencyForksOffItsPrerequisite() {
        let t = Track(name: "T", root: .goal("t", "T", [
            .goal("a", "Apply", [task("draft", due: "2026-12-03"), task("send", due: "2026-12-08")]),
            .goal("b", "Interview", [task("prep", due: "2026-12-10", after: ["a/send"]), task("other", due: "2026-12-12")]),
        ]))
        let l = layout(t)
        let prep = l.node(["b", "prep"])!
        XCTAssertEqual(prep.parentPath, ["a", "send"], "a same-track path in `after` (no track id)")
        XCTAssertEqual(prep.edge, .fork)
        XCTAssertEqual(prep.structuralParent, "Interview")
        XCTAssertEqual(prep.column, 3, "one column right of its prerequisite")
        XCTAssertEqual(kids(l, ["b"]), ["other"])
        XCTAssertTrue(l.edges.contains(.init(from: ["a", "send"], to: ["b", "prep"], kind: .fork)))
        XCTAssertTrue(l.edges.contains(.init(from: ["b"], to: ["b", "other"], kind: .structural)))
        XCTAssertNil(l.node(["b", "other"])?.structuralParent)

        // Its prerequisite done and hidden: it goes back under its own goal.
        var done = t
        done.root.children[0].children[1].done = true
        let l2 = layout(done)
        XCTAssertEqual(l2.node(["b", "prep"])?.parentPath, ["b"])
        XCTAssertEqual(l2.node(["b", "prep"])?.edge, .structural)
        // With Show done on, it still forks off the (done) prerequisite.
        XCTAssertEqual(layout(done, includeDone: true).node(["b", "prep"])?.parentPath, ["a", "send"])
    }

    func testMultipleAftersHangOffTheLatestDated() {
        let t = Track(name: "T", root: .goal("t", "T", [
            task("x", due: "2026-12-05"),
            task("y", due: "2026-12-09"),
            task("z"),
            task("w", due: "2026-12-15", after: ["t/x", "t/z", "t/y"]),
        ]))
        let w = layout(t, in: [t]).node(["w"])!
        XCTAssertEqual(w.parentPath, ["y"], "latest-dated; undated counts after dated ones")
        XCTAssertEqual(w.alsoWaitsOn, ["x", "z"])
        XCTAssertEqual(w.edge, .fork)
    }

    func testCyclesAndBadAddressesFallBack() {
        // a ↔ b, and a goal that waits on a task inside itself, and one that names a missing node.
        let t = Track(name: "T", root: .goal("t", "T", [
            task("a", due: "2026-12-03", after: ["b"]),
            task("b", due: "2026-12-04", after: ["a"]),
            {
                var g = TrackNode.goal("g", "G", [task("inner", due: "2026-12-06"), task("c", due: "2026-12-07", after: ["g"])])
                g.after = ["g/inner"]
                return g
            }(),
            task("m", due: "2026-12-08", after: ["nope/missing", "t/also-missing", ""]),
            // h waits on its own part k (ignored); k waits on g/c (outside h, so it forks).
            .goal("h", "H", [task("k", due: "2026-12-09", after: ["g/c"])]),
        ]))
        var t2 = t
        t2.root.children[4].after = ["h/k"]
        let l = layout(t2)
        XCTAssertEqual(Set(l.nodes.map(\.id)), Set(["", "a", "b", "g", "g/inner", "g/c", "m", "h", "h/k"]), "every node placed once")
        let a = l.node(["a"])!, b = l.node(["b"])!
        XCTAssertTrue((a.edge == .fork) != (b.edge == .fork), "only one side of a ↔ b can fork")
        XCTAssertEqual(l.node(["g"])?.parentPath, [], "never hangs off its own part")
        XCTAssertEqual(l.node(["g", "c"])?.parentPath, ["g"], "never off its own goal")
        XCTAssertEqual(l.node(["m"])?.parentPath, [])
        XCTAssertEqual(l.node(["m"])?.waits, [])
        XCTAssertEqual(l.node(["h", "k"])?.parentPath, ["g", "c"])
        XCTAssertEqual(l.node(["h"])?.parentPath, [], "h after its own part k: ignored")
        // A real loop through the structure: p (goal) after q2, q2 after r, r is inside p.
        let loop = Track(name: "L", root: .goal("l", "L", [
            {
                var p = TrackNode.goal("p", "P", [task("r", due: "2026-12-02")])
                p.after = ["q/q2"]
                return p
            }(),
            .goal("q", "Q", [task("q2", due: "2026-12-03", after: ["p/r"])]),
        ]))
        let ll = layout(loop)
        XCTAssertEqual(ll.nodes.count, 5)
        XCTAssertTrue(ll.node(["p"])?.edge == .fork || ll.node(["q", "q2"])?.edge == .fork)
        XCTAssertFalse(ll.node(["p"])?.edge == .fork && ll.node(["q", "q2"])?.edge == .fork, "the cycle is broken")
        XCTAssertEqual(ll.edges.count, 4, "a tree: one edge into each node but the root")
    }

    func testCrossTrackAndOutOfViewAftersAreBadges() {
        let other = Track(name: "Research", root: .goal("research", "Research", [task("lab-yes", due: "2026-12-04")]))
        let t = Track(name: "Paid work", root: .goal("pw", "Paid work", [
            .goal("pt", "Part-time", [task("apply", due: "2026-12-06", after: ["research/lab-yes", "pw/summer/s1"])]),
            .goal("summer", "Summer", [task("s1", due: "2026-12-02")]),
        ]))
        let all = [t, other]
        let apply = layout(t, in: all).node(["pt", "apply"])!
        XCTAssertEqual(apply.parentPath, ["summer", "s1"])
        XCTAssertEqual(apply.waits, [TrackTreeLayout.Wait(trackName: "Research", title: "lab-yes", done: false)])
        XCTAssertEqual(apply.waits.first?.label, "waits on Research: lab-yes")
        // Viewing only Part-time: Summer is out of view, so it's a badge too.
        let sub = layout(t, under: ["pt"], in: all)
        XCTAssertEqual(sub.nodes.first?.path, ["pt"])
        XCTAssertEqual(sub.node(["pt", "apply"])?.parentPath, ["pt"])
        XCTAssertEqual(sub.node(["pt", "apply"])?.column, 1)
        XCTAssertEqual(sub.node(["pt", "apply"])?.waits.map(\.label), ["waits on Research: lab-yes", "waits on s1"])
    }

    func testCollapseAndRows() {
        let t = Track(name: "T", root: .goal("t", "T", [
            .goal("g", "G", [task("a", due: "2026-12-02"), task("b", due: "2026-12-03"), task("c", due: "2026-12-04", after: ["g/b"])]),
            task("d", due: "2026-12-09"),
        ]))
        let l = layout(t)
        XCTAssertEqual(l.node(["g", "a"])?.row, 0)
        XCTAssertEqual(l.node(["g", "c"])?.row, 1, "c forks off b, one column out, same row")
        XCTAssertEqual(l.node(["g", "c"])?.column, 3)
        XCTAssertEqual(l.node(["g"])?.row, 0, "level with its first part")
        XCTAssertEqual(l.node(["d"])?.row, 2)
        XCTAssertEqual(l.node(["g", "c"])?.structuralParent, "G", "in: G")
        let folded = layout(t, collapsed: [["g"]])
        XCTAssertNil(folded.node(["g", "a"]))
        XCTAssertEqual(folded.node(["g"])?.collapsed, true)
        XCTAssertEqual(folded.node(["g"])?.hiddenCount, 3)
        XCTAssertEqual(folded.rows, 2)
        XCTAssertEqual(layout(t, collapsed: [["d"]]).node(["d"])?.collapsed, false, "a leaf can't collapse")
    }

    func testSixtyTaskTrack() {
        var goals: [TrackNode] = []
        for g in 0..<6 {
            goals.append(.goal("g\(g)", "Goal \(g)", (0..<11).map { i in
                task("t\(g)-\(i)", due: i % 4 == 3 ? nil : String(format: "2026-12-%02d", 1 + (i * 7 + g) % 28),
                     after: i > 0 && i % 3 == 0 ? ["g\((g + 1) % 6)/t\((g + 1) % 6)-\(i - 1)"] : [])
            }))
        }
        let t = Track(name: "Big", root: .goal("big", "Big", goals))
        let l = layout(t)
        XCTAssertEqual(l.nodes.count, 1 + 6 + 66)
        XCTAssertEqual(l.edges.count, l.nodes.count - 1)
        XCTAssertEqual(Set(l.nodes.map(\.id)).count, l.nodes.count)
        XCTAssertGreaterThanOrEqual(l.rows, 1)
    }
}
