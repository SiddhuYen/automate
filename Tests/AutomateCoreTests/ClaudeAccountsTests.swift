import XCTest
@testable import AutomateCore

final class ClaudeAccountsTests: XCTestCase {
    func testLimitErrors() {
        for t in ["You've hit your limit · resets 3pm (America/Los_Angeles)", "You\u{2019}ve hit your session limit",
                  "Usage limit reached", "Claude AI usage limit reached|1765400000", "You're out of extra usage"] {
            XCTAssertTrue(ClaudeAccounts.isLimitError(t), t)
        }
        for t in ["You've hit your Fable limit", "Fable limit reached · continuing on Fable uses usage credits",
                  "You've hit your fast limit", "Done. I checked the usage limit docs.", "Failed to authenticate", ""] {
            XCTAssertFalse(ClaudeAccounts.isLimitError(t), t)
        }
    }

    private func window(_ name: String, _ u: Double, status: String = "allowed", resets: TimeInterval = 3600,
                        now: Date) -> UsageWindow {
        UsageWindow(name: name, utilization: u, resetsAt: now.addingTimeInterval(resets), status: status)
    }

    func testChoosingAnAccount() {
        let now = Date()
        var s = AccountSwitch()
        XCTAssertEqual(s.best(secondReady: true, guardPercent: 90, now: now), .main)
        // Main past the loop guard: the second one takes over, but only if it's ready.
        s.note([window("seven_day", 0.95, now: now)], for: .main, now: now)
        XCTAssertEqual(s.best(secondReady: false, guardPercent: 90, now: now), .main)
        XCTAssertEqual(s.best(secondReady: true, guardPercent: 90, now: now), .second)
        XCTAssertEqual(s.best(secondReady: true, guardPercent: 0, now: now), .main) // guard off
        // Main ran out (rejected): out until that window resets.
        XCTAssertTrue(s.note([window("five_hour", 1, status: "rejected", resets: 7200, now: now)], for: .main, now: now))
        XCTAssertTrue(s.isOut(.main, now: now))
        XCTAssertEqual(s.outUntil[.main], now.addingTimeInterval(7200))
        s.active = .second
        // Both out: stay where it is.
        s.markOut(.second, now: now)
        XCTAssertEqual(s.best(secondReady: true, guardPercent: 90, now: now), .second)
        // Main's limit reset and the stale readings expired: back to main.
        let later = now.addingTimeInterval(3 * 3600)
        XCTAssertEqual(s.best(secondReady: true, guardPercent: 90, now: later), .main)
    }

    func testModelLimitsDontStopTheAccount() {
        let now = Date()
        var s = AccountSwitch()
        XCTAssertFalse(s.note([window("seven_day_fable", 1, status: "rejected", now: now)], for: .main, now: now))
        XCTAssertEqual(s.level(.main, guardPercent: 90, now: now), 0)
        XCTAssertEqual(s.best(secondReady: true, guardPercent: 90, now: now), .main)
    }

    func testOutWithoutAResetTimeIsRetriedInAnHour() {
        let now = Date()
        var s = AccountSwitch()
        s.markOut(.main, now: now)
        XCTAssertEqual(s.outUntil[.main], now.addingTimeInterval(3600))
        XCTAssertFalse(s.isOut(.main, now: now.addingTimeInterval(3601)))
    }

    func testSavedStateRoundTrips() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var s = AccountSwitch()
        s.active = .second
        s.note([window("seven_day", 0.5, now: now)], for: .second, now: now)
        s.markOut(.main, now: now)
        let back = try JSONDecoder().decode(AccountSwitch.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testRequestEnvironment() {
        var r = ClaudeRequest(prompt: "hi", cwd: URL(fileURLWithPath: "/tmp"))
        var env = r.environment(base: ["CLAUDE_CONFIG_DIR": "/stray"], path: "/bin")
        XCTAssertNil(env["CLAUDE_CONFIG_DIR"], "the main account = Claude Code's default folder")
        r.configDir = "/Users/x/.claude-second"
        env = r.environment(base: [:], path: "/bin")
        XCTAssertEqual(env["CLAUDE_CONFIG_DIR"], "/Users/x/.claude-second")
    }

    func testSetUpLinksSharedPartsAndCopiesMCPServers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("accounts-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let main = root.appendingPathComponent("main")
        try fm.createDirectory(at: main.appendingPathComponent("projects/-Users-x"), withIntermediateDirectories: true)
        try "{}".write(to: main.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: main.appendingPathComponent("skills"), withIntermediateDirectories: true)
        let mainConfig = root.appendingPathComponent("main.json")
        try #"{"mcpServers":{"abliterated":{"command":"x"}},"oauthAccount":{"emailAddress":"main@x"}}"#
            .write(to: mainConfig, atomically: true, encoding: .utf8)

        let second = root.appendingPathComponent("second")
        // Claude Code already made its own projects folder (one session in it) and config with the sign-in.
        try fm.createDirectory(at: second.appendingPathComponent("projects/-Users-y"), withIntermediateDirectories: true)
        try "s".write(to: second.appendingPathComponent("projects/-Users-y/abc.jsonl"), atomically: true, encoding: .utf8)
        try #"{"oauthAccount":{"emailAddress":"second@x"}}"#
            .write(to: second.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let linked = try ClaudeAccounts.setUp(folder: second.path, main: main, mainConfig: mainConfig)
        XCTAssertEqual(Set(linked), ["projects", "settings.json", "skills"])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: second.appendingPathComponent("projects").path),
                       main.appendingPathComponent("projects").path)
        XCTAssertTrue(fm.fileExists(atPath: main.appendingPathComponent("projects/-Users-y/abc.jsonl").path),
                      "its own session moved into the shared folder")
        XCTAssertTrue(ClaudeAccounts.isSetUp(folder: second.path, main: main))
        let cfg = try JSONSerialization.jsonObject(with: Data(contentsOf: second.appendingPathComponent(".claude.json"))) as! [String: Any]
        XCTAssertNotNil((cfg["mcpServers"] as? [String: Any])?["abliterated"])
        XCTAssertEqual((cfg["oauthAccount"] as? [String: Any])?["emailAddress"] as? String, "second@x", "its sign-in info stays")
        // Running it again changes nothing.
        XCTAssertEqual(Set(try ClaudeAccounts.setUp(folder: second.path, main: main, mainConfig: mainConfig)),
                       ["projects", "settings.json", "skills"])
        XCTAssertThrowsError(try ClaudeAccounts.setUp(folder: main.path, main: main, mainConfig: mainConfig))
    }
}

final class RestartResumeTests: XCTestCase {
    func testParseAndTake() throws {
        let a = UUID(), b = UUID()
        XCTAssertEqual(RestartResume.parse(Data(#"{"threads":["\#(a)","\#(b)","\#(a)","junk"]}"#.utf8)), [a, b])
        XCTAssertEqual(RestartResume.parse(Data(#"["\#(b)"]"#.utf8)), [b])
        XCTAssertEqual(RestartResume.parse(Data("nope".utf8)), [])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"threads":["\#(a)"]}"#.utf8).write(to: dir.appendingPathComponent(RestartResume.fileName))
        XCTAssertEqual(RestartResume.take(from: dir, now: Date().addingTimeInterval(2 * 86_400)), [], "too old")
        try Data(#"{"threads":["\#(a)"]}"#.utf8).write(to: dir.appendingPathComponent(RestartResume.fileName))
        XCTAssertEqual(RestartResume.take(from: dir), [a])
        XCTAssertEqual(RestartResume.take(from: dir), [], "read once")
    }
}
