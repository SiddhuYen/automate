import Foundation

/// When Claude Code's sign-in stops working, every run fails the same way until you sign in again. Automate
/// recognises that failure and stops starting things, instead of sending the next message into the same error.
public enum SignInHold {
    /// How the CLI words a sign-in failure in print mode (CLI 2.1.322), lowercased. Matched at the start of the
    /// error only, so a reply that merely talks about signing in never counts.
    static let prefixes = [
        "failed to authenticate", "not logged in", "please run /login", "invalid api key",
        "oauth token revoked", "login expired", "login reached its time limit", "authentication required",
    ]

    /// True if a failed run's error text says Claude Code needs signing in again.
    public static func isSignInProblem(_ errorText: String) -> Bool {
        let t = errorText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if prefixes.contains(where: { t.hasPrefix($0) }) { return true }
        return t.hasPrefix("api error: 401") && t.contains("authentication_error")
    }

    public static let resumeNote = "[Automate] Your last turn was cut off because Claude Code's sign-in on this "
        + "Mac had expired. It's signed in again now: pick up where you left off."

    /// What to send once sign-in works again: the same message if Claude never got to work on it, otherwise a note
    /// to carry on (the session already has the message and the work done so far).
    public static func resend(_ message: String, startedWork: Bool) -> String {
        startedWork ? resumeNote : message
    }
}
