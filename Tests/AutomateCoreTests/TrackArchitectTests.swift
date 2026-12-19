import XCTest
@testable import AutomateCore

final class TrackArchitectTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    lazy var now = cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12))!

    /// A clean track following the pattern.
    let good = """
    {
      "id": "lab",
      "kind": "goal",
      "title": "Research at a lab",
      "rule": "all",
      "group": "active",
      "project": null,
      "vision": "Do real research this year",
      "goalDate": "2027-02-14",
      "standing": "6 plans written, 0 sent",
      "children": [
        {"id": "join", "kind": "goal", "title": "Join one lab", "rule": "any", "weight": 3, "children": [
          {"id": "smith", "kind": "goal", "title": "Smith lab says yes", "rule": "all", "children": [
            {"id": "email", "kind": "task", "title": "Email Smith", "owner": "draft", "due": "2026-11-20T18:00", "done": false, "prompt": "Draft the email."},
            {"id": "yes", "kind": "task", "title": "Lab says yes", "owner": "me", "done": false}]},
          {"id": "jones", "kind": "task", "title": "Jones says yes", "owner": "me", "done": false}]},
        {"id": "programs", "kind": "goal", "title": "Two paid programs", "rule": {"atLeast": 2}, "children": [
          {"id": "p1", "kind": "task", "title": "Program 1", "owner": "me", "done": true},
          {"id": "p2", "kind": "task", "title": "Program 2", "owner": "me", "done": false},
          {"id": "p3", "kind": "task", "title": "Program 3", "owner": "me", "done": false}]}
      ]
    }
    """

    func lint(_ text: String, creating: Bool = true) -> TrackLint.Report {
        TrackLint.lint(text: text, creating: creating, now: now, calendar: cal)[0]
    }

    func testCleanTrack() {
        let r = lint(good)
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(r.warnings, [])
        XCTAssertEqual(r.taskCount, 6)
        XCTAssertEqual(r.track?.id, "lab")
        XCTAssertEqual(r.track?.version, 2)
    }

    func testErrors() {
        func errors(_ from: String, _ to: String) -> [String] {
            let text = good.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(text, good, from)
            return lint(text).errors
        }
        XCTAssertTrue(lint("{ nope").errors.first?.hasPrefix("Invalid JSON") == true)
        XCTAssertTrue(errors("\"id\": \"p3\"", "\"id\": \"p2\"").contains { $0.contains("Duplicate id \"p2\"") })
        XCTAssertTrue(errors("\"rule\": \"any\", \"weight\": 3, \"children\": [", "\"rule\": \"any\", \"weight\": 3, \"children\": [], \"x\": [")
            .contains { $0.contains("goal with no children") })
        XCTAssertTrue(errors("\"title\": \"Jones says yes\", \"owner\": \"me\", \"done\": false}",
                             "\"title\": \"Jones says yes\", \"owner\": \"me\", \"done\": false, \"children\": [{\"id\": \"z\"}]}")
            .contains { $0.contains("task with children") })
        XCTAssertTrue(errors("\"rule\": \"any\"", "\"rule\": \"some\"").contains { $0.contains("bad rule") })
        XCTAssertTrue(errors("{\"atLeast\": 2}", "{\"atLeast\": 4}").contains { $0.contains("at least 4 of only 3") })
        XCTAssertTrue(errors("\"due\": \"2026-11-20T18:00\"", "\"due\": \"next friday\"").contains { $0.contains("can't read due") })
        XCTAssertTrue(errors("\"goalDate\": \"2027-02-14\"", "\"goalDate\": \"Feb 14\"").contains { $0.contains("goalDate") })
        XCTAssertTrue(errors("\"vision\": \"Do real research this year\",", "").contains { $0.contains("missing \"vision\"") })
        XCTAssertTrue(errors("\"standing\": \"6 plans written, 0 sent\"", "\"standing\": \"\"").contains { $0.contains("missing \"standing\"") })
        XCTAssertTrue(errors("\"group\": \"active\"", "\"group\": \"work\"").contains { $0.contains("group \"work\"") })
        XCTAssertTrue(errors(", \"prompt\": \"Draft the email.\"", "").contains { $0.contains("open draft task without a \"prompt\"") })
        XCTAssertTrue(errors("\"owner\": \"draft\"", "\"owner\": \"bob\"").contains { $0.contains("owner must be") })
        XCTAssertTrue(errors("\"kind\": \"task\", \"title\": \"Program 3\"", "\"kind\": \"chore\", \"title\": \"Program 3\"")
            .contains { $0.contains("\"kind\" must be") })
        // A done draft task needs no prompt.
        XCTAssertEqual(errors("\"done\": false, \"prompt\": \"Draft the email.\"", "\"done\": true"), [])
    }

    func testWarnings() {
        func warnings(_ from: String, _ to: String, creating: Bool = true) -> [String] {
            let text = good.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(text, good, from)
            return lint(text, creating: creating).warnings
        }
        let long = String(repeating: "x", count: 61)
        XCTAssertTrue(warnings("\"title\": \"Program 3\"", "\"title\": \"\(long)\"").contains { $0.contains("61 characters") })
        let words = Array(repeating: "word", count: 61).joined(separator: " ")
        XCTAssertTrue(warnings("\"prompt\": \"Draft the email.\"", "\"prompt\": \"\(words)\"").contains { $0.contains("61 words") })
        let single = good.replacingOccurrences(of: #",\s*\{"id": "jones"[^}]*\}"#, with: "", options: .regularExpression)
        XCTAssertNotEqual(single, good)
        XCTAssertTrue(lint(single).warnings.contains { $0.contains("join: a goal with one child") }, "\(lint(single))")
        // Overdue at creation, but not for a track already in use.
        XCTAssertTrue(warnings("2026-11-20T18:00", "2026-11-10T18:00").contains { $0.contains("already overdue") })
        XCTAssertFalse(warnings("2026-11-20T18:00", "2026-11-10T18:00", creating: false).contains { $0.contains("already overdue") })
    }

    func testDepthTaskCountAndPillarWarnings() {
        func deep(_ n: Int) -> String {
            n == 0 ? "{\"id\": \"t\", \"kind\": \"task\", \"title\": \"T\", \"owner\": \"me\", \"done\": false}"
                : "{\"id\": \"g\(n)\", \"kind\": \"goal\", \"title\": \"G\", \"rule\": \"all\", \"children\": [\(deep(n - 1)), {\"id\": \"x\(n)\", \"kind\": \"task\", \"title\": \"X\", \"owner\": \"me\", \"done\": false}]}"
        }
        func track(_ kids: [String]) -> String {
            "{\"id\": \"r\", \"kind\": \"goal\", \"title\": \"R\", \"rule\": \"all\", \"group\": \"active\", \"vision\": \"v\", \"standing\": \"s\", \"children\": [\(kids.joined(separator: ","))]}"
        }
        XCTAssertTrue(lint(track([deep(6), deep(0).replacingOccurrences(of: "\"t\"", with: "\"t0\"")])).warnings.contains { $0.contains("levels deep") })
        XCTAssertFalse(lint(track([deep(3), deep(0).replacingOccurrences(of: "\"t\"", with: "\"t0\"")])).warnings.contains { $0.contains("levels deep") })
        let many = (0..<91).map { "{\"id\": \"t\($0)\", \"kind\": \"task\", \"title\": \"T\", \"owner\": \"me\", \"done\": false}" }
        let wide = lint(track(many))
        XCTAssertTrue(wide.warnings.contains { $0.contains("91 tasks") })
        XCTAssertTrue(wide.warnings.contains { $0.contains("91 top-level parts") })
        XCTAssertTrue(lint(track([many[0]])).warnings.contains { $0.contains("1 top-level parts") })
    }

    func testWholeFileLintsEachTrack() {
        let file = "{\"version\": 2, \"tracks\": [\(good), \(good.replacingOccurrences(of: "\"group\": \"active\"", with: "\"group\": \"x\""))]}"
        let reports = TrackLint.lint(text: file, now: now, calendar: cal)
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports[0].errors, [])
        XCTAssertFalse(reports[1].errors.isEmpty)
    }

    func testCommandLine() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ok = dir.appendingPathComponent("lab.json")
        try good.write(to: ok, atomically: true, encoding: .utf8)
        let bad = dir.appendingPathComponent("bad.json")
        try good.replacingOccurrences(of: "\"rule\": \"any\"", with: "\"rule\": 3").write(to: bad, atomically: true, encoding: .utf8)

        XCTAssertNil(TrackLint.commandLine(["Automate"]))
        let (out, code) = try XCTUnwrap(TrackLint.commandLine(["Automate", "--lint-track", ok.path], now: now))
        XCTAssertEqual(code, 0)
        XCTAssertTrue(out.contains("Research at a lab [lab] · active · 13% done · 6 tasks"), out)
        XCTAssertTrue(out.contains("Join one lab [any 1 of 2] 0%"), out)
        XCTAssertTrue(out.contains("OK: no errors or warnings."))
        let (badOut, badCode) = try XCTUnwrap(TrackLint.commandLine(["Automate", "--lint-track", bad.path], now: now))
        XCTAssertEqual(badCode, 1)
        XCTAssertTrue(badOut.contains("ERROR") && badOut.contains("FAILED"), badOut)
        XCTAssertEqual(TrackLint.commandLine(["Automate", "--lint-track", dir.appendingPathComponent("none.json").path])?.code, 2)
        XCTAssertEqual(TrackLint.commandLine(["Automate", "--lint-track"])?.code, 2)
        XCTAssertTrue(TrackArchitect.commandLine(["Automate", "--track-pattern"])?.contains("# Format") == true)
    }

    // MARK: Staging

    func testAcceptAppendsOrReplacesAndKeepsTheRest() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("staging-\(UUID().uuidString)")
        let staging = dir.appendingPathComponent("staging")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let tracksFile = dir.appendingPathComponent("tracks.json")
        let live = """
        {
         "version": 1,
         "updated": "2026-11-16T00:15:00-08:00",
         "custom": [1, 2],
         "tracks": [
          {
           "id": "cs",
           "name": "CS",
           "group": "school",
           "milestones": []
          },
          {
           "id": "lab",
           "name": "Old lab plan",
           "group": "active",
           "milestones": []
          }
         ]
        }

        """
        try live.write(to: tracksFile, atomically: true, encoding: .utf8)

        // A new track is added at the end; a proposal with errors is refused.
        let newTrack = good.replacingOccurrences(of: "\"id\": \"lab\"", with: "\"id\": \"lab2\"")
        try newTrack.write(to: staging.appendingPathComponent("lab2.json"), atomically: true, encoding: .utf8)
        try good.replacingOccurrences(of: "\"rule\": \"any\"", with: "\"rule\": \"most\"")
            .write(to: staging.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        try "{\"version\": 2, \"tracks\": []}".write(to: staging.appendingPathComponent("whole.json"), atomically: true, encoding: .utf8)
        let list = TrackStaging.proposals(in: staging, now: now, calendar: cal)
        XCTAssertEqual(Set(list.map(\.id)), ["lab2.json", "broken.json", "whole.json"])
        XCTAssertFalse(try XCTUnwrap(list.first { $0.id == "broken.json" }).canAccept)
        XCTAssertFalse(try XCTUnwrap(list.first { $0.id == "whole.json" }).canAccept)
        XCTAssertTrue(try XCTUnwrap(list.first { $0.id == "lab2.json" }).canAccept)
        XCTAssertThrowsError(try TrackStaging.accept(staging.appendingPathComponent("broken.json"), into: tracksFile, now: now))
        XCTAssertEqual(try String(contentsOf: tracksFile, encoding: .utf8), live, "a refused accept writes nothing")

        let fp = TrackStaging.fingerprint(staging)
        var file = try TrackStaging.accept(staging.appendingPathComponent("lab2.json"), into: tracksFile, now: now)
        XCTAssertEqual(file.tracks.map(\.id), ["cs", "lab", "lab2"])
        XCTAssertEqual(file.tracks[2].version, 2)
        XCTAssertEqual(file.version, 2, "a file holding a v2 track counts as v2 (for the thread note)")
        XCTAssertEqual(file.root["custom"], .array([.number("1"), .number("2")]))
        var text = try String(contentsOf: tracksFile, encoding: .utf8)
        XCTAssertTrue(text.contains("\"version\": 1"), "the file's own fields stay as they were")
        XCTAssertFalse(fm.fileExists(atPath: staging.appendingPathComponent("lab2.json").path))
        XCTAssertTrue(fm.fileExists(atPath: staging.appendingPathComponent("accepted/lab2.json").path))
        XCTAssertNotEqual(TrackStaging.fingerprint(staging), fp)

        // Same id: replaces that track in place (its position kept).
        try good.write(to: staging.appendingPathComponent("lab.json"), atomically: true, encoding: .utf8)
        file = try TrackStaging.accept(staging.appendingPathComponent("lab.json"), into: tracksFile, now: now)
        XCTAssertEqual(file.tracks.map(\.id), ["cs", "lab", "lab2"])
        XCTAssertEqual(file.tracks[1].name, "Research at a lab")
        text = try String(contentsOf: tracksFile, encoding: .utf8)
        XCTAssertFalse(text.contains("Old lab plan"))
        XCTAssertTrue(text.contains("\"id\": \"cs\",\n   \"name\": \"CS\""), "the other tracks keep their layout")

        // Discard moves it aside (twice: no clobbering).
        try TrackStaging.discard(staging.appendingPathComponent("broken.json"))
        try good.write(to: staging.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        try TrackStaging.discard(staging.appendingPathComponent("broken.json"))
        let discarded = try fm.contentsOfDirectory(atPath: TrackStaging.discardedDir(staging).path)
        XCTAssertEqual(discarded.count, 2)
        XCTAssertEqual(TrackStaging.proposals(in: staging, now: now).map(\.id), ["whole.json"], "subfolders aren't proposals")
    }

    // MARK: Architect prompt

    func testPromptForNewTrack() {
        let c = TrackArchitect.Context(tracksFile: URL(fileURLWithPath: "/d/tracks/tracks.json"),
                                       stagingDir: URL(fileURLWithPath: "/d/tracks/staging"),
                                       lintCommand: "'/A/Automate' --lint-track",
                                       memoryFile: URL(fileURLWithPath: "/d/memory/lab-1.md"),
                                       projectFolder: URL(fileURLWithPath: "/code/lab"), now: now)
        let p = TrackArchitect.prompt(.init(goal: "Get research at a university lab!", group: "active", project: "University Research",
                                            notes: "Paid only."), context: c)
        XCTAssertTrue(p.contains("Build a NEW track for this big goal: Get research at a university lab!"))
        XCTAssertTrue(p.contains("/d/tracks/staging/get-research-at-a-university-lab.json"))
        XCTAssertTrue(p.contains("'/A/Automate' --lint-track \"/d/tracks/staging/get-research-at-a-university-lab.json\""))
        XCTAssertTrue(p.contains("/d/memory/lab-1.md") && p.contains("/code/lab") && p.contains("Calendar"))
        XCTAssertTrue(p.contains("Paid only.") && p.contains("\"University Research\""))
        XCTAssertTrue(p.contains("Never edit /d/tracks/tracks.json"))
        XCTAssertTrue(p.contains(TrackArchitect.pattern) && p.contains("# Format"))
        XCTAssertTrue(p.contains("Monday, 2026-11-16"))
    }

    func testPromptForReplan() {
        let c = TrackArchitect.Context(tracksFile: URL(fileURLWithPath: "/d/tracks/tracks.json"),
                                       stagingDir: URL(fileURLWithPath: "/d/tracks/staging"), lintCommand: "lint", now: now)
        let p = TrackArchitect.prompt(.init(goal: "A in Algorithms", group: "school", project: nil, mode: .replan(trackId: "algorithms")),
                                      context: c)
        XCTAssertTrue(p.contains("RE-PLAN the existing track `algorithms`"))
        XCTAssertTrue(p.contains("keep its id, its `done` and its `threadId`"))
        XCTAssertTrue(p.contains("/d/tracks/staging/algorithms.json"))
        XCTAssertTrue(p.contains("null (research threads)"))
        XCTAssertFalse(p.contains("this project's memory"))
    }

    func testSuggestedId() {
        XCTAssertEqual(TrackArchitect.suggestedId(for: "Get research at a university lab"), "get-research-at-a-university-lab")
        XCTAssertEqual(TrackArchitect.suggestedId(for: "garden: an AI hardware company worth $100M+"), "garden-an-ai-hardware-company-worth")
        XCTAssertEqual(TrackArchitect.suggestedId(for: "!!!"), "new-track")
    }

    /// The embedded pattern must match the human copy, when it's on this Mac.
    func testPatternMatchesTheFile() throws {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Automate/tracks/TRACK-PATTERN.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw XCTSkip("no TRACK-PATTERN.md here") }
        XCTAssertEqual(TrackArchitect.pattern, text.trimmingCharacters(in: .newlines),
                       "TRACK-PATTERN.md and TrackArchitect.pattern differ: update the one that's behind")
    }

    func testThreadNoteSendsWholeTrackChangesToStaging() {
        let p = Tracks.threadPrompt(file: URL(fileURLWithPath: "/d/tracks/tracks.json"), version: 2, app: "/A/Automate", hasV1: true)
        XCTAssertTrue(p.contains("/A/Automate --track-pattern") && p.contains("/d/tracks/staging/<id>.json")
                      && p.contains("--lint-track") && p.contains("milestones → tasks"))
        XCTAssertLessThan(p.count, 1700)
    }
}
