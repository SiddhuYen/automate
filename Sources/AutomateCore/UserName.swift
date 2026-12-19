import Foundation

/// What Claude's prompts call the person using Automate (Settings → General → About you → "Your name").
/// Set by the app at launch and whenever settings change; "the user" while it's empty.
public enum UserName {
    nonisolated(unsafe) public static var current = ""

    /// "Sam", or "the user".
    public static var name: String {
        let n = current.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "the user" : n
    }

    /// For the start of a sentence: "Sam", or "The user".
    public static var Name: String {
        let n = name
        return n == "the user" ? "The user" : n
    }
}
