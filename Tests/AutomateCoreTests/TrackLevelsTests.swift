import XCTest
@testable import AutomateCore

final class TrackLevelsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now = cal.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 16))!

    /// Career: summer (any: apps | referral), part-time (all, one task waiting, one after the other), materials (met).
    func career() -> Track {
        var waiting = TrackNode.task("thanks", "Send the thank-you", due: "2026-11-16T21:00")
        waiting.status = .waiting(who: "Initech", until: "2026-11-30")
        var second = TrackNode.task("second", "Prep the second round", due: "2026-11-18")
        second.after = ["parttime/first"]
        var going = TrackNode.task("going", "Polish the resume", due: "2026-12-01")
        going.status = .inProgress
        return Track(name: "Career", root: .goal("career", "Career", [
            .goal("summer", "Summer internship", rule: .any, [
                .goal("apps", "Offer from applications", [
                    .goal("forms", "Every form sent", [.task("northwind", "Submit Northwind", due: "2026-11-18T21:00"),
                                                       .task("globex", "Submit Globex", due: "2026-11-20T21:00"),
                                                       .task("old", "Submit Old", due: "2026-11-01", done: true)]),
                    .task("someday", "Write a cover letter template")]),
                .goal("referral", "Offer through a referral", [.task("ask", "Ask Taylor for a referral", due: "2026-11-25")]),
            ]),
            .goal("parttime", "Part-time role", [waiting, .task("first", "First round", due: "2026-11-19"), second]),
            .goal("materials", "Materials", rule: .any, [.task("site", "Site live", done: true), .task("pdf", "Fix the PDF", due: "2026-11-17")]),
            .goal("network", "Network", [going, .task("dm", "DM Alex", due: "2026-11-17T20:00")]),
        ]))
    }

    func ids(_ items: [TrackItem]) -> [String] { items.map { $0.path.last! } }

    func testNextIsPerSubtreeDueOrderInProgressFirst() {
        let t = career()
        XCTAssertEqual(ids(TrackLevel.next(t, under: [], now: now, calendar: cal)), ["going", "dm", "northwind"],
                       "in progress first, then due soonest across the whole track")
        XCTAssertEqual(ids(TrackLevel.next(t, under: ["summer"], limit: 5, now: now, calendar: cal)),
                       ["northwind", "globex", "ask", "someday"], "only this subtree; undated last; done never")
        XCTAssertEqual(ids(TrackLevel.next(t, under: ["summer", "apps", "forms"], now: now, calendar: cal)), ["northwind", "globex"])
        XCTAssertEqual(ids(Tracks.nextItems(t, now: now, calendar: cal)), ids(TrackLevel.next(t, now: now, calendar: cal)),
                       "the track's card uses the same rule")
    }

    func testNextRespectsStatusAndAfter() {
        let t = career()
        XCTAssertEqual(ids(TrackLevel.next(t, under: ["parttime"], now: now, calendar: cal)), ["first"],
                       "waiting and after-not-done are skipped")
        XCTAssertNil(TrackLevel.heldReason(t, under: ["parttime"], now: now, calendar: cal), "something is next: no reason")
        // Everything left under a goal is held → the reason shows instead.
        var held = t
        held.root.children[1].children[1].done = true // first round done → second is free
        XCTAssertEqual(ids(TrackLevel.next(held, under: ["parttime"], now: now, calendar: cal)), ["second"])
        held.root.children[1].children[2].done = true
        XCTAssertEqual(TrackLevel.heldReason(held, under: ["parttime"], now: now, calendar: cal), .waiting(who: "Initech", until: "2026-11-30"))
    }

    func testMetBranchesDropOut() {
        let t = career()
        XCTAssertTrue(TrackLevel.next(t, under: ["materials"], now: now, calendar: cal).isEmpty, "a met any goal has no next step")
        XCTAssertFalse(TrackLevel.next(t, limit: 20, now: now, calendar: cal).contains { $0.path.last == "pdf" })
        XCTAssertTrue(TrackLevel.isMoot(t, path: ["materials", "pdf"]))
        XCTAssertFalse(TrackLevel.isMoot(t, path: ["materials", "site"]), "the done one isn't moot")
        XCTAssertFalse(TrackLevel.isMoot(t, path: ["summer", "apps"]))
        // Summer met through the referral → the applications branch is not needed.
        var met = t
        met.root.children[0].children[1].children[0].done = true
        let parts = TrackLevel.parts(of: met.node(at: ["summer"])!)
        XCTAssertTrue(parts.goals.isEmpty)
        XCTAssertEqual(parts.finished.map(\.node.id), ["referral", "apps"])
        XCTAssertEqual(parts.finished.map(\.finish), [.met, .notNeeded], "met first, then not needed, at the end")
        XCTAssertTrue(TrackLevel.next(met, under: ["summer"], now: now, calendar: cal).isEmpty)
    }

    func testPartsSplitGoalsAndTasks() {
        let t = career()
        let apps = TrackLevel.parts(of: t.node(at: ["summer", "apps"])!)
        XCTAssertEqual(apps.goals.map(\.id), ["forms"], "goals with parts are cards")
        XCTAssertEqual(apps.tasks.map(\.id), ["someday"], "leaves are the task list")
        let root = TrackLevel.parts(of: t.root)
        XCTAssertEqual(root.goals.map(\.id), ["summer", "parttime", "network"])
        XCTAssertEqual(root.finished.map(\.node.id), ["materials"])
        XCTAssertEqual(TrackLevel.parts(of: t.node(at: ["summer", "apps", "forms"])!).tasks.map(\.id), ["northwind", "globex", "old"],
                       "done tasks stay in the list in file order")
    }

    func testSubTrackLabels() {
        let t = career()
        let items = TrackLevel.openItems(t, under: [], now: now, calendar: cal)
        func label(_ id: String, from level: [String]) -> String? {
            TrackLevel.label(items.first { $0.path.last == id }!, from: level, in: t)
        }
        XCTAssertEqual(label("northwind", from: []), "Summer internship › … › Every form sent", "long chains keep first and last")
        XCTAssertEqual(label("northwind", from: ["summer"]), "Offer from applications › Every form sent")
        XCTAssertEqual(label("northwind", from: ["summer", "apps"]), "Every form sent")
        XCTAssertNil(label("northwind", from: ["summer", "apps", "forms"]), "right at this level: no label")
        XCTAssertEqual(label("dm", from: []), "Network")
    }

    func testNavigationLevelsAndBreadcrumbs() {
        let tracks = [career()]
        func level(_ a: String) -> (String, [String], [String]?)? {
            TrackNav.level(for: NodeAddress(a)!, in: tracks).map { ($0.track, $0.path, $0.highlight) }
        }
        XCTAssertEqual(level("career")?.1, [])
        XCTAssertEqual(level("career/summer/apps")?.1, ["summer", "apps"], "a goal opens as its own level")
        XCTAssertNil(level("career/summer/apps")?.2)
        let task = level("career/summer/apps/forms/globex")
        XCTAssertEqual(task?.1, ["summer", "apps", "forms"], "a task opens its parent's level…")
        XCTAssertEqual(task?.2, ["summer", "apps", "forms", "globex"], "…highlighted")
        XCTAssertEqual(level("career/summer/nope/deeper")?.1, ["summer"], "unknown ids: the deepest level that exists")
        XCTAssertNil(level("nope/x"))

        XCTAssertEqual(TrackNav.up(track: "career", path: ["summer", "apps"]).path, ["summer"])
        XCTAssertEqual(TrackNav.up(track: "career", path: ["summer"]).path, [])
        XCTAssertNil(TrackNav.up(track: "career", path: []).track, "a track → the overview")
        XCTAssertNil(TrackNav.up(track: nil, path: []).track)

        let crumbs = TrackNav.crumbs(tracks[0], path: ["summer", "apps"])
        XCTAssertEqual(crumbs.map(\.title), ["Tracks", "Career", "Summer internship", "Offer from applications"])
        XCTAssertNil(crumbs[0].track)
        XCTAssertEqual(crumbs[2].path, ["summer"])
    }

    func testTrackLinks() {
        XCTAssertEqual(AutomateURL.parse(URL(string: "automate://track/algorithms/problem-sets-strong/ps8-submitted")!),
                       .track(address: "algorithms/problem-sets-strong/ps8-submitted"))
        XCTAssertEqual(AutomateURL.parse(URL(string: "automate://track/career")!), .track(address: "career"))
        XCTAssertEqual(AutomateURL.parse(URL(string: "automate://tracks")!), .open(page: "tracks", id: nil))
    }
}
