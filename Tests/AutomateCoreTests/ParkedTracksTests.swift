import XCTest
@testable import AutomateCore

/// The Email and Calendar pages follow the tracks: parked tracks fade, tags follow a node that became its own track.
final class ParkedTracksTests: XCTestCase {
    let tracks = [
        Track(name: "Contoso", root: .goal("contoso", "Contoso", [.goal("quality", "Quality work", [.task("t", "Do it")])])),
        Track(name: "Paid work", root: .goal("paid-work", "Paid work", [.goal("part-time", "Part time", [.task("x", "X")])])),
        Track(name: "Research", group: "parked", root: .goal("research", "Research", [.goal("cold", "Cold", [.task("c", "Email")])])),
    ]

    func testTagFollowsANodeIntoItsOwnTrack() {
        XCTAssertEqual(MailBoard.resolve("paid-work/part-time/contoso", tracks: tracks), "contoso")
        XCTAssertEqual(MailBoard.resolve("paid-work/part-time/contoso/quality", tracks: tracks), "contoso/quality")
        XCTAssertEqual(MailBoard.resolve("paid-work/part-time", tracks: tracks), "paid-work/part-time")
        XCTAssertNil(MailBoard.resolve("algorithms/final", tracks: tracks))
        XCTAssertNil(MailBoard.resolve(nil, tracks: tracks))
    }

    func testParkedMailIsLastAndOutOfNeedsYou() throws {
        let f = try MailBoard.parse("""
        {"custom_threads": {}, "threads": [
          {"id": "m1", "subject": "Cold", "last": "2026-12-05", "tag": "research/cold", "state": "draft"},
          {"id": "m2", "subject": "Offer", "last": "2026-12-04", "tag": "paid-work/part-time/contoso", "state": "reply"},
          {"id": "m3", "subject": "Gone", "last": "2026-12-04", "tag": "algorithms", "state": "fyi"}]}
        """)
        XCTAssertEqual(MailBoard.needsYou(f, tracks: tracks).map(\.id), ["m2"])
        XCTAssertTrue(MailBoard.isParked("research/cold", tracks: tracks))
        let s = MailBoard.sections(f, tracks: tracks)
        XCTAssertEqual(s.map(\.id), ["contoso", "research", "?"])
        XCTAssertEqual(s.map(\.parked), [false, true, false])
        XCTAssertEqual(s[0].groups.first?.threads.map(\.id), ["m2"])
    }

    func testEventsForParkedTracks() throws {
        // Old files (no `tracks`) still load.
        let old = try JSONDecoder().decode(CalendarRoles.self, from: Data(#"{"replaceable": {"r1": "contoso/quality/t"}, "containers": [{"title": "Contoso", "track": "contoso"}]}"#.utf8))
        XCTAssertEqual(old.replaceable.count, 1)
        XCTAssertTrue(old.tracks.isEmpty)

        let roles = CalendarRoles(containers: [.init(title: "Contoso", track: "contoso")],
                                  tracks: [.init(prefix: "Robot Lab", track: "research"), .init(prefix: "Lab", track: "research")])
        func ev(_ title: String) -> CalendarEvent { CalendarEvent(id: title, title: title, start: Date(), end: Date().addingTimeInterval(3600)) }
        XCTAssertEqual(roles.track(of: ev("Robot Lab: n=20 run")), "research")
        XCTAssertEqual(roles.track(of: ev("Lab applications open")), "research")
        XCTAssertNil(roles.track(of: ev("Labs meeting")), "a prefix only matches at a word break")
        XCTAssertEqual(roles.role(of: ev("Robot Lab: plot"), tracks: tracks), .parked)
        XCTAssertEqual(roles.role(of: ev("Contoso"), tracks: tracks), .container(track: "contoso"))
        XCTAssertEqual(roles.role(of: ev("Gym"), tracks: tracks), .fixed)
    }

    func testParkedBlocksStayOutOfTheDayFlow() {
        let now = Date()
        let parked = DayBlock(id: "p", title: "Robot Lab", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(3000), parked: true)
        let gym = DayBlock(id: "g", title: "Gym", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))
        let flow = DayFlow.make([parked, gym], log: DayLog(day: DayLog.dayKey(now)), now: now)
        XCTAssertNil(flow.now)
        XCTAssertEqual(flow.next?.id, "g")
    }
}
