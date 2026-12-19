import Foundation

/// Which command line a thread's conversation lives in. Claude Code (Anthropic and local models) and the
/// Antigravity CLI (Gemini, `AgyCLI`) each keep their own conversations, so a session id from one means nothing
/// to the other: switching a thread's model across them must start a new conversation there, handed the
/// transcript so far (`handoff`), instead of resuming an id the other CLI answers "not found" to.
public enum SessionEngine: String, Codable, Sendable {
    case claude, agy

    public static func of(model: String?) -> SessionEngine { ClaudeModels.isAgy(model) ? .agy : .claude }

    public var label: String { self == .agy ? "Gemini (agy)" : "Claude" }

    /// Where agy keeps its conversations (`<id>.db`).
    public static var agyRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli/conversations")
    }

    /// The CLI `sessionId` belongs to: the one saved with the thread, else the one holding its file; nil = unknown
    /// (then it's resumed as before).
    public static func owner(of sessionId: String, saved: SessionEngine?,
                             claudeRoot: URL = SessionImport.defaultRoot, agyRoot: URL = agyRoot) -> SessionEngine? {
        if let saved { return saved }
        if SessionMove.find(sessionId: sessionId, root: claudeRoot) != nil { return .claude }
        if FileManager.default.fileExists(atPath: agyRoot.appendingPathComponent(sessionId + ".db").path) { return .agy }
        return nil
    }

    /// Goes in front of the first message on the new CLI: the conversation so far (your messages and the replies,
    /// no tool calls), the most recent part if it's long.
    public static func handoff(items: [TranscriptItem], from: SessionEngine, to: SessionEngine,
                               limit: Int = 16_000) -> String {
        var body = TranscriptExport.markdown(title: "Conversation so far", items: items, includeTools: false)
        if body.count > limit { body = "…(earlier part cut)…\n" + String(body.suffix(limit)) }
        return "<earlier-conversation>\nThis thread ran on \(from.label) until now and continues here on \(to.label). "
            + "Its conversation so far (you are continuing it; \"You\" is the user):\n\n" + body
            + "\n</earlier-conversation>\n\n"
    }
}
