import XCTest
@testable import AutomateCore

/// `SCHED_LIVE_TRACKS=<tracks.json> SCHED_LIVE_EVENTS=<list_events result files, comma-separated>
///  swift test --filter SchedulerLiveTests`: the plan for real data, printed. Writes nothing.
final class SchedulerLiveTests: XCTestCase {
    func testLiveDryRun() throws {
        let env = ProcessInfo.processInfo.environment
        guard let tracksPath = env["SCHED_LIVE_TRACKS"], let files = env["SCHED_LIVE_EVENTS"] else { throw XCTSkip("set SCHED_LIVE_*") }
        var tracks = try Tracks.load(URL(fileURLWithPath: tracksPath)).tracks
        let events = files.split(separator: ",").flatMap { f in
            (try? Data(contentsOf: URL(fileURLWithPath: String(f)))).flatMap { Scheduler.parseGoogleEvents($0) } ?? []
        }
        let now = env["SCHED_NOW"].flatMap(Scheduler.parseDate) ?? Date()
        let r = SchedulerRules()
        print("EVENTS \(events.count), now \(Scheduler.stamp(now))")
        let links = Scheduler.lifeplanLinks(tracks: tracks, events: events, now: now)
        for l in links {
            print("LINK \(l.address) \"\(l.taskTitle)\" ← \"\(l.event.title)\" \(l.event.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
        }
        tracks = Scheduler.applying(Dictionary(links.map { ($0.address, PlannedEvent(id: $0.event.id, start: $0.event.start, end: $0.event.end, linked: true)) },
                                               uniquingKeysWith: { a, _ in a }), to: tracks)
        let (plan, unplaced) = Scheduler.plan(tracks: tracks, events: events, rules: r, now: now)
        for s in plan {
            print("PLAN \(s.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))–\(s.end.formatted(.dateTime.hour().minute())) \(s.title) [\(s.trackName), \(s.effort.kind.rawValue) \(s.effort.minutes)m\(s.effort.guessed ? "?" : "")]\(s.overdue ? " OVERDUE" : "")\(s.moment ? " (moment: add the event)" : "")\(s.onDueDay ? " (on due day)" : "")")
        }
        for m in Scheduler.passedMoments(tracks: tracks, events: events, now: now) {
            print("MOMENT \(m.address) \"\(m.title)\" was \(m.at.formatted(.dateTime.weekday(.abbreviated).hour().minute())) → Did it happen?")
        }
        for u in unplaced { print("UNPLACED \(u.address) \"\(u.title)\": \(u.reason)") }
        for w in Scheduler.capacity(tracks: tracks, events: events, rules: r, now: now) {
            print("CAPACITY \(w.text) (other \(Scheduler.hours(w.otherMinutes)) due first; free \(Scheduler.hours(w.freeMinutes))) → \(w.suggestion)")
        }
    }
}
