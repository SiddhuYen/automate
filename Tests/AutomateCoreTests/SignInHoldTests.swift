import XCTest
@testable import AutomateCore

final class SignInHoldTests: XCTestCase {
    func testRecognisesTheCLIsSignInErrors() {
        for text in [
            "Failed to authenticate: OAuth session expired and could not be refreshed",
            "Failed to authenticate. API Error: 401 {\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"}}",
            "Failed to authenticate: this login reached its time limit · Sign in again to continue",
            "Not logged in · Please run /login",
            "Please run /login · API Error: 401",
            "Invalid API key · Please run /login",
            "OAuth token revoked · Please run /login",
            "Login expired · Please run /login",
            "  failed to authenticate: OAuth token revoked. Please log in again or contact your administrator.\n",
            "API Error: 401 {\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key\"}}",
        ] {
            XCTAssertTrue(SignInHold.isSignInProblem(text), text)
        }
    }

    func testOtherFailuresAreNotSignInProblems() {
        for text in [
            "", "error_max_turns", "claude exited with status 143",
            "API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)",
            "You've hit your usage limit · resets 3pm", "API Error: 529 Overloaded",
            "API Error: 401 something else",
            // A lock held by another session clears by itself; it is not a signed-out Mac.
            "OAuth access token could not be refreshed: another Claude Code process is holding the refresh lock",
            // Talking about the error is not the error.
            "The thread said \"Failed to authenticate: OAuth session expired\", so I restarted it.",
            "If you are not logged in, please run /login.",
        ] {
            XCTAssertFalse(SignInHold.isSignInProblem(text), text)
        }
    }

    func testResendKeepsTheMessageUnlessWorkHadStarted() {
        XCTAssertEqual(SignInHold.resend("Build the page", startedWork: false), "Build the page")
        XCTAssertEqual(SignInHold.resend("Build the page", startedWork: true), SignInHold.resumeNote)
        // Coordinator threads must not treat the note as a message from the user (it would reset the task budget).
        XCTAssertTrue(SignInHold.resumeNote.hasPrefix("[Automate]"))
    }
}
