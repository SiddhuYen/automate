import XCTest
@testable import AutomateCore

final class ModelFallbackTests: XCTestCase {
    func testHighestOpusIsTheNewestPinnedOpus() {
        XCTAssertEqual(ModelFallback.highestOpus, "claude-opus-5-5")
    }

    func testRecognisesTheCLIsFableLimitErrors() {
        for text in [
            "Fable limit reached · continuing on Fable uses usage credits, and the prompt to confirm went unanswered "
                + "— nothing was sent · answer it where this session is running, or /model to change",
            "Fable 5.2 now uses usage credits · the prompt to confirm went unanswered — nothing was sent",
            "You've reached your Fable limit.",
            "You've used your included Fable usage for this week. Continuing on Opus uses usage credits.",
            "Your model policy only allows Fable 5.2, which requires usage credits · /model to set it up",
            "Auto mode doesn't run on Sonnet 5.5, and Fable requires usage credits · /model to pick another model",
        ] {
            XCTAssertTrue(ModelFallback.isFableLimit(text), text)
        }
    }

    func testOtherFailuresDontSwitch() {
        for text in [
            "", "You've hit your usage limit · resets 3pm", "API Error: 529 Overloaded",
            "Fable is experiencing high load, please use /model to switch to Sonnet",
            "Opus 5.5 requires usage credits",
            "Not logged in · Please run /login",
        ] {
            XCTAssertFalse(ModelFallback.isFableLimit(text), text)
        }
    }

    func testDoesntSwitchWhenAlreadyOnTheBestOpus() {
        let error = "You've reached your Fable limit."
        XCTAssertTrue(ModelFallback.shouldSwitch(model: "fable", errorText: error))
        XCTAssertTrue(ModelFallback.shouldSwitch(model: "claude-fable-5-2", errorText: error))
        XCTAssertFalse(ModelFallback.shouldSwitch(model: ModelFallback.highestOpus, errorText: error))
    }

    func testResendKeepsTheMessageUnlessWorkHadStarted() {
        XCTAssertEqual(ModelFallback.resend("Build the page", startedWork: false, to: "claude-opus-5-5"), "Build the page")
        let note = ModelFallback.resend("Build the page", startedWork: true, to: "claude-opus-5-5")
        XCTAssertTrue(note.hasPrefix("[Automate]"))
        XCTAssertTrue(note.contains("Opus 5.5"))
    }

    func testParsesTheCLIsOwnSwitchAwayFromFable() {
        let line = #"{"type":"system","subtype":"model_consent_fallback","choice":"cancelled","original_model":"claude-fable-5-2","fallback_model":"claude-opus-5-5","persisted_as_default":false,"content":"Switched to Opus 5.5 for this session · Fable 5.2 requires usage credits · /model to change","uuid":"u","session_id":"s"}"#
        XCTAssertEqual(ClaudeEventParser.parse(line: line), [
            .modelSwitched(from: "claude-fable-5-2", to: "claude-opus-5-5",
                           note: "Switched to Opus 5.5 for this session · Fable 5.2 requires usage credits · /model to change"),
        ])
        var items: [TranscriptItem] = []
        var outcome = TranscriptReducer.Outcome()
        for e in ClaudeEventParser.parse(line: line) { TranscriptReducer.apply(e, to: &items, outcome: &outcome) }
        XCTAssertEqual(items.map(\.kind), [.info])
    }
}
