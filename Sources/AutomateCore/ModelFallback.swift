import Foundation

/// When a thread on Fable runs out of its Fable allowance, it moves to the best Opus and carries on, instead of
/// stopping or (Claude Code's own offer) continuing on Fable with paid usage credits.
public enum ModelFallback {
    /// Where a thread goes when Fable is used up: the newest pinned Opus in the model list.
    public static var highestOpus: String {
        ClaudeModels.versions.first(where: { $0.id.hasPrefix("claude-opus-") })?.id ?? "opus"
    }

    /// True if a failed run's error says the Fable allowance is used up (CLI 2.1.322 wording, e.g.
    /// "Fable limit reached · continuing on Fable uses usage credits, and the prompt to confirm went unanswered",
    /// "You've reached your Fable limit", "Fable 5.2 requires usage credits"). Only the start of the error counts,
    /// and "Fable is experiencing high load" is not a limit.
    public static func isFableLimit(_ errorText: String) -> Bool {
        let t = String(errorText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(300))
        guard t.contains("fable") else { return false }
        return t.contains("fable limit") || t.contains("included fable usage") || t.contains("usage credits")
    }

    /// Whether a thread whose run failed with `errorText` should switch to Opus and try again. Never when it's
    /// already on that Opus (so it can't loop), and never for a local or Gemini (agy) model (no Fable allowance).
    public static func shouldSwitch(model: String, errorText: String) -> Bool {
        isFableLimit(errorText) && model != highestOpus && !ClaudeModels.isLocal(model) && !ClaudeModels.isAgy(model)
    }

    public static func switchedNote(to model: String) -> String {
        "Fable's usage limit is used up, so this thread switched to \(ClaudeModels.label(for: model)) and is carrying on."
    }

    public static func resumeNote(to model: String) -> String {
        "[Automate] Your last turn stopped because the Fable usage limit ran out. You're on "
            + "\(ClaudeModels.label(for: model)) now: pick up where you left off."
    }

    /// What to send on the new model: the same message if Claude never got to work on it, otherwise a note to carry
    /// on (the session already has the message and the work done so far).
    public static func resend(_ message: String, startedWork: Bool, to model: String) -> String {
        startedWork ? resumeNote(to: model) : message
    }
}
