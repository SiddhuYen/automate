import XCTest
@testable import AutomateCore

/// `claude -p` stays alive after its result while background tasks run (seen live with CLI 2.1.325).
final class BackgroundTasksTests: XCTestCase {
    func testParsesBackgroundTasksChanged() {
        let started = #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"bpv8mgfxg","run_id":"0mwh5gejw-628c6e7b","task_type":"local_bash","description":"Sleep 6 seconds then echo hi"}],"session_id":"s","uuid":"u"}"#
        XCTAssertEqual(ClaudeEventParser.parse(line: started), [
            .backgroundTasks([ClaudeBackgroundTask(id: "bpv8mgfxg", type: "local_bash", description: "Sleep 6 seconds then echo hi")]),
        ])
        let done = #"{"type":"system","subtype":"background_tasks_changed","tasks":[],"session_id":"s","uuid":"u"}"#
        XCTAssertEqual(ClaudeEventParser.parse(line: done), [.backgroundTasks([])])
    }

    func testBackgroundTasksAddNothingToTheTranscript() {
        var items: [TranscriptItem] = []
        var outcome = TranscriptReducer.Outcome()
        TranscriptReducer.apply(.backgroundTasks([ClaudeBackgroundTask(id: "a", type: "monitor", description: "x")]),
                                to: &items, outcome: &outcome)
        XCTAssertTrue(items.isEmpty)
    }
}
